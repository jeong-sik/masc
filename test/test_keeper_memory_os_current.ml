open Alcotest

module Current = Masc.Keeper_memory_os_current
module Types = Masc.Keeper_memory_os_types

let repo_root =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root -> root
  | None -> Sys.getcwd ()
;;

let with_temp_keepers f =
  let path = Filename.temp_file "memory-os-current-" ".dir" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree path)
    (fun () -> f path)
;;

let fact ?(claim = "claim") () : Types.fact =
  { claim
  ; category = Types.Constraint
  ; first_seen = 100.0
  ; last_seen = 100.0
  ; origin = { kind = Types.Authored; trace_id = "trace" }
  ; basis = Types.Observed Types.Transcript
  }
;;

let board_ref ?comment_id post_id =
  match Types.board_ref_of_ids ~post_id ~comment_id with
  | Ok board -> board
  | Error error -> failf "board ref fixture: %s" (Types.wire_error_to_string error)
;;

let board_fact ?(claim = "board claim") ?comment_id post_id : Types.fact =
  { (fact ~claim ()) with
    basis = Types.Observed (Types.Board (board_ref ?comment_id post_id))
  }
;;

let source kind =
  { Current.kind; trace_id = "trace" }
;;

let require_ok = function
  | Ok value -> value
  | Error message -> fail message
;;

let require_some = function
  | Some value -> value
  | None -> fail "expected current snapshot"
;;

let write_snapshot ~keepers_dir ?(keeper_id = "keeper") ?(now = 200.0) ?revision ?(facts = []) () =
  let next_revision =
    match revision with
    | Some rev -> rev
    | None ->
      (match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
       | Ok None -> 1
       | Ok (Some prev) -> prev.revision + 1
       | Error detail -> fail detail)
  in
  let snapshot : Current.t =
    { revision = next_revision
    ; updated_at = now
    ; source = source Current.Librarian
    ; facts
    ; change = { added = facts; removed = []; retained = 0; invalidated = [] }
    }
  in
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file_atomic path (Yojson.Safe.to_string (Current.to_json snapshot)) |> require_ok;
  snapshot
;;

let memory_snapshot_readers =
  [ "ordinary", (fun keepers_dir ->
      Current.read_for_keepers_dir ~keepers_dir ~keeper_id:"keeper"
      |> Result.map (Option.map (fun (snapshot : Current.t) -> snapshot.revision)))
  ; "source-bound", (fun keepers_dir ->
      Masc.Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir ~keeper_id:"keeper"
      |> Result.map (Option.map (fun (snapshot : Masc.Keeper_memory_source_current.t) ->
        snapshot.revision)))
  ]
;;

let check_snapshot_revisions ~keepers_dir expected =
  List.iter (fun (store, read) ->
    match read keepers_dir with
    | Ok revision -> check (option int) store expected revision
    | Error detail -> failf "%s: %s" store detail) memory_snapshot_readers
;;

let check_snapshot_read_errors ~keepers_dir =
  List.iter (fun (store, read) ->
    check bool (store ^ " preserves the read failure") true
      (Result.is_error (read keepers_dir))) memory_snapshot_readers
;;

let with_readable_memory_stores f =
  with_temp_keepers @@ fun keepers_dir ->
  ignore (write_snapshot ~keepers_dir ~facts:[ fact () ] ());
  let module Source = Masc.Keeper_memory_source_current in
  let source : Source.t =
    { revision = 1; updated_at = 200.; trace_id = "trace"; facts = []; invalidations = [] }
  in
  Out_channel.with_open_bin (Source.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper")
    (fun channel -> output_string channel (Yojson.Safe.to_string (Source.to_json source)));
  check_snapshot_revisions ~keepers_dir (Some 1);
  f keepers_dir
;;

let test_snapshot_reads_preserve_missing_directories () =
  with_temp_keepers @@ fun parent ->
  let keepers_dir = Filename.concat parent "fresh/keepers/" in
  check_snapshot_revisions ~keepers_dir None;
  check (list string) "no owners in a new tree" []
    (require_ok (Current.list_keeper_ids_with_suffix ~keepers_dir ~suffix:Current.suffix))
;;

let test_snapshot_read_attempts () =
  let module S = Masc.Librarian_recovery_laws.Sampling in
  let read attempts =
    let remaining = ref attempts in
    let observe _ =
      match !remaining with
      | [] -> fail "read past a terminal observation"
      | next :: rest -> remaining := rest; next
    in
    S.poll observe 2
  in
  let appeared = S.miss Appeared false "appeared" in
  check bool "the first bytes stop the retry"
    true (read [ appeared; appeared; Found "new" ] = Found "new");
  check bool "a later file cannot erase a read error"
    true (read [ appeared; Fault "denied"; Found "later" ] = Fault "denied");
  check bool "a broken path cannot stand for missing bytes"
    true (read [ S.miss Gone false "broken" ] = Fault "broken");
  check bool "a confirmed miss can follow a short-lived file"
    true (read [ appeared; S.miss Gone true "unused" ] = Empty);
  check bool "exhausted attempts remain unresolved"
    true (read [ appeared; appeared; appeared; Found "too late" ] = Changed)
;;

let test_snapshot_reads_preserve_missing_files () =
  with_temp_keepers @@ fun keepers_dir ->
  check_snapshot_revisions ~keepers_dir None
;;

let test_snapshot_reads_follow_the_writer_directory_alias () =
  with_readable_memory_stores @@ fun keepers_dir ->
  let alias = Filename.concat keepers_dir "directory-alias" in
  Unix.symlink keepers_dir alias;
  Fun.protect ~finally:(fun () -> Sys.remove alias) (fun () ->
    check_snapshot_revisions ~keepers_dir:alias (Some 1);
    check (list string) "a directory alias retains its owners" ["keeper"]
      (require_ok (Current.list_keeper_ids_with_suffix ~keepers_dir:(alias ^ "/")
                     ~suffix:Current.suffix)))
;;

let test_snapshot_reads_preserve_file_aliases () =
  with_readable_memory_stores @@ fun keepers_dir ->
  let paths =
    [ Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper"
    ; Masc.Keeper_memory_source_current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper"
    ]
  in
  List.iter (fun path ->
    let target = path ^ ".target" in
    Unix.rename path target;
    Unix.symlink target path) paths;
  check_snapshot_revisions ~keepers_dir (Some 1)
;;

let test_snapshot_reads_reject_broken_directory_bindings () =
  with_temp_keepers @@ fun root ->
  let link = Filename.concat root "bound" in
  Unix.symlink (Filename.concat root "missing-target") link;
  Fun.protect ~finally:(fun () -> Unix.unlink link) @@ fun () ->
  List.iter
    (fun keepers_dir ->
      check_snapshot_read_errors ~keepers_dir;
      List.iter (fun path ->
        check bool "broken directory cannot produce an empty boot inventory" true
          (Result.is_error
             (Current.list_keeper_ids_with_suffix ~keepers_dir:path ~suffix:Current.suffix)))
        [ keepers_dir; keepers_dir ^ "/"; keepers_dir ^ "///" ];
      (match Current.read_classified_with_fingerprint ~keepers_dir ~keeper_id:"keeper" with
       | Current.Io_unreadable _, None -> ()
       | _ -> fail "broken ancestry cannot give an absent or fingerprinted snapshot");
      (match Current.inspect_for_boot ~keepers_dir ~keeper_id:"keeper" with
       | Current.Boot_unreadable _ -> ()
       | _ -> fail "boot cannot admit broken ancestry"))
    [ link; Filename.concat link "fresh/keepers" ]
;;

let test_snapshot_fallback_preserves_lock_failure () =
  with_readable_memory_stores @@ fun keepers_dir ->
  let open Masc in
  let path = Keeper_memory_os_current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" in
  let sidecar = File_lock_eio.lock_file_path path in
  Unix.mkdir sidecar 0o700;
  Fun.protect ~finally:(fun () -> Unix.rmdir sidecar) (fun () ->
    match Keeper_memory_snapshot_file.read_locked path with
    | Error _ -> ()
    | Ok _ -> fail "a directory at the lock cannot authorize a read");
  (match Keeper_memory_snapshot_file.read_locked path with
   | Ok (Some _) -> ()
   | Error detail -> fail detail
   | Ok None -> fail "successful fallback must not lose the existing snapshot")
;;

let test_snapshot_reads_reject_non_directory_parents () =
  with_readable_memory_stores @@ fun keepers_dir ->
  let file = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" in
  check_snapshot_read_errors ~keepers_dir:file;
  check_snapshot_read_errors ~keepers_dir:(Filename.concat file "child");
  check_snapshot_revisions ~keepers_dir (Some 1)
;;

let with_denied_mode path mode f =
  let previous = (Unix.stat path).Unix.st_perm in
  Unix.chmod path mode;
  Fun.protect ~finally:(fun () -> Unix.chmod path previous) f
;;

let test_snapshot_reads_preserve_parent_permission_failure () =
  (* Root bypasses this OS permission check; do not count it as exercised. *)
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_readable_memory_stores @@ fun keepers_dir ->
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" in
  with_denied_mode keepers_dir 0o600 (fun () ->
    (match Unix.stat path with
     | exception Unix.Unix_error (Unix.EACCES, _, _) -> ()
     | _ -> fail "fixture must deny parent-directory search");
    check_snapshot_read_errors ~keepers_dir);
  check_snapshot_revisions ~keepers_dir (Some 1)
;;

let test_snapshot_reads_preserve_leaf_permission_failure () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_readable_memory_stores @@ fun keepers_dir ->
  let ordinary = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" in
  let source =
    Masc.Keeper_memory_source_current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper"
  in
  with_denied_mode ordinary 0o000 (fun () ->
    with_denied_mode source 0o000 (fun () ->
      check_snapshot_read_errors ~keepers_dir));
  check_snapshot_revisions ~keepers_dir (Some 1)
;;

let with_memory_read_fs fs test () =
  let previous = Fs_compat.get_fs_opt () in
  let install = function
    | None -> Fs_compat.clear_fs ()
    | Some fs -> Fs_compat.set_fs fs
  in
  install fs;
  Fun.protect ~finally:(fun () -> install previous) (fun () ->
    check bool "requested filesystem branch is active"
      (Option.is_some fs) (Fs_compat.has_fs ());
    test ())
;;

let in_memory_read_eio test () =
  Eio_main.run (fun env ->
    with_memory_read_fs (Some (Eio.Stdenv.fs env)) test ())
;;

let test_cancel_during_snapshot_read () =
  let open Masc in
  with_readable_memory_stores @@ fun keepers_dir ->
  let path = Keeper_memory_os_current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" in
  let entered, signal_entered = Eio.Promise.create () in
  let context, signal_context = Eio.Promise.create () in
  let release = Semaphore.Binary.make false in
  let done_reading = Atomic.make false and cancelled = ref false in
  let before_read () =
    Eio.Promise.resolve signal_entered ();
    Semaphore.Binary.acquire release
  in
  Eio.Fiber.both
    (fun () ->
      Eio.Cancel.sub @@ fun cancel ->
      Eio.Promise.resolve signal_context cancel;
      (match Keeper_memory_snapshot_file.For_testing.read ~before_read path with
       | exception Eio.Cancel.Cancelled _ -> cancelled := true
       | Ok _ | Error _ -> fail "cancelled snapshot read returned a value");
      Atomic.set done_reading true)
    (fun () ->
      let cancel = Eio.Promise.await context in
      Eio.Promise.await entered;
      Fun.protect ~finally:(fun () -> Semaphore.Binary.release release) @@ fun () ->
      Eio.Cancel.cancel cancel Exit;
      Eio.Fiber.yield ();
      check bool "cancellation joins the reader" false (Atomic.get done_reading));
  check bool "cancellation reached the caller" true !cancelled;
  check_snapshot_revisions ~keepers_dir (Some 1)
;;

let test_snapshot_reads_reject_dangling_symlinks () =
  with_temp_keepers @@ fun keepers_dir ->
  let paths =
    [ Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper"
    ; Masc.Keeper_memory_source_current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper"
    ]
  in
  List.iter (fun path -> Unix.symlink (path ^ ".missing-target") path) paths;
  check_snapshot_read_errors ~keepers_dir
;;

let test_source_snapshot_rejects_out_of_range_timestamps () =
  with_temp_keepers @@ fun keepers_dir ->
  let module Source = Masc.Keeper_memory_source_current in
  let path = Source.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" in
  let write_raw raw =
    Out_channel.with_open_bin path (fun channel -> output_string channel raw)
  in
  let valid : Source.t =
    { revision = 1
    ; updated_at = 200.0
    ; trace_id = "trace"
    ; facts = []
    ; invalidations =
        [ { source_path = "docs/spec.md"
          ; invalidated_at = 200.0
          ; reason = Source.Source_changed
          }
        ]
    }
  in
  write_raw (Yojson.Safe.to_string (Source.to_json valid));
  (match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" with
   | Ok (Some snap) -> check int "valid snapshot loads" 1 snap.revision
   | Ok None -> fail "expected valid source snapshot"
   | Error detail -> fail detail);
  let bad_updated_at =
    Yojson.Safe.to_string (Source.to_json { valid with updated_at = 1e18 })
  in
  let bad_invalidated_float =
    Yojson.Safe.to_string
      (Source.to_json
         { valid with
           invalidations =
             [ { source_path = "docs/spec.md"
               ; invalidated_at = 1e18
               ; reason = Source.Source_changed
               }
             ]
         })
  in
  let bad_invalidated_int =
    Printf.sprintf
      {|{"revision":1,"updated_at":200.0,"trace_id":"trace","facts":[],"invalidations":[{"source_path":"docs/spec.md","invalidated_at":%d,"reason":"source_changed"}]}|}
      Int.max_int
  in
  List.iter
    (fun (label, raw) ->
      write_raw raw;
      check bool (label ^ " rejected") true
        (Result.is_error (Source.read_for_keepers_dir ~keepers_dir ~keeper_id:"keeper")))
    [ "updated_at=1e18", bad_updated_at
    ; "invalidated_at=1e18", bad_invalidated_float
    ; "invalidated_at=Int.max_int", bad_invalidated_int
    ]
;;

let test_ordinary_read_survives_concurrent_first_snapshot_creation () =
  with_temp_keepers @@ fun keepers_dir ->
  let rounds = 60 in
  let current_round = Atomic.make (-1) in
  let stop = Atomic.make false in
  let writer_done = Atomic.make false in
  let writer =
    Domain.spawn (fun () ->
      Fun.protect
        ~finally:(fun () -> Atomic.set writer_done true)
        (fun () ->
          for i = 0 to rounds - 1 do
            while Atomic.get current_round < i && not (Atomic.get stop) do
              Domain.cpu_relax ()
            done;
            if not (Atomic.get stop) then (
              let keeper_id = Printf.sprintf "concurrent-%d" i in
              ignore (write_snapshot ~keepers_dir ~keeper_id ~revision:1 ~facts:[ fact () ] ()))
          done))
  in
  let failure = ref None in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set stop true;
      Domain.join writer)
    (fun () ->
      for i = 0 to rounds - 1 do
        if Option.is_none !failure then (
          let keeper_id = Printf.sprintf "concurrent-%d" i in
          Atomic.set current_round i;
          let rec poll () =
            match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
            | Ok None when Atomic.get writer_done ->
              (match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
               | Ok (Some snap) when snap.revision = 1 -> ()
               | Ok (Some snap) ->
                 failure := Some (Printf.sprintf "unexpected revision %d" snap.revision)
               | Ok None -> failure := Some "writer exited before creating snapshot"
               | Error detail -> failure := Some detail)
            | Ok None ->
              Domain.cpu_relax ();
              poll ()
            | Ok (Some snap) ->
              if snap.revision <> 1 then
                failure := Some (Printf.sprintf "unexpected revision %d" snap.revision)
            | Error detail -> failure := Some detail
          in
          poll ())
      done);
  match !failure with
  | None -> ()
  | Some detail -> failf "concurrent first-snapshot read failed: %s" detail
;;

let snapshot_read_cases =
  [ "fresh directories are absent", test_snapshot_reads_preserve_missing_directories
  ; "missing files are absent", test_snapshot_reads_preserve_missing_files
  ; "directory aliases remain readable", test_snapshot_reads_follow_the_writer_directory_alias
  ; "file aliases remain readable", test_snapshot_reads_preserve_file_aliases
  ; "dangling symlinks are errors", test_snapshot_reads_reject_dangling_symlinks
  ; "dangling parent aliases are unreadable", test_snapshot_reads_reject_broken_directory_bindings
  ; "unavailable fallback lock is an error", test_snapshot_fallback_preserves_lock_failure
  ; "non-directory parents are errors", test_snapshot_reads_reject_non_directory_parents
  ; "parent permission failure is an error", test_snapshot_reads_preserve_parent_permission_failure
  ; "leaf permission failure remains an error", test_snapshot_reads_preserve_leaf_permission_failure
  ]
;;

let fact_ids facts =
  List.map Types.memory_id facts
;;

let derived_fact ~claim derivations =
  Types.derived
    ~claim
    ~category:Types.Fact
    ~now:100.0
    ~origin:{ kind = Types.Authored; trace_id = "trace" }
    ~derivations
  |> require_ok
;;

let test_memory_id_is_exact_claim_derived_state () =
  let first = fact ~claim:"exact claim" () in
  let same_claim = { first with category = Types.Lesson } in
  let different_bytes = fact ~claim:" exact claim" () in
  check string "non-content fields do not change id"
    (Types.memory_id first)
    (Types.memory_id same_claim);
  check bool "different claim bytes change id"
    true
    (not (String.equal (Types.memory_id first) (Types.memory_id different_bytes)));
  check int "sha256 id length" 71 (String.length (Types.memory_id first))
;;

let test_derivation_contract_canonicalizes_sets_and_rejects_duplicate_rules () =
  let first = fact ~claim:"first premise" () in
  let second = fact ~claim:"second premise" () in
  let derived =
    derived_fact
      ~claim:"canonical conclusion"
      [ { rule_id = "canonical_rule"
        ; premise_ids = [ Types.memory_id second; Types.memory_id first ]
        }
      ]
  in
  (match derived.basis with
   | Types.Derived [ derivation ] ->
     check (list string) "premise set has canonical order"
       (List.sort String.compare [ Types.memory_id first; Types.memory_id second ])
       derivation.premise_ids
   | Types.Derived _ | Types.Observed _ -> fail "unexpected canonical basis");
  match
    Types.derived
      ~claim:"duplicate rules"
      ~category:Types.Fact
      ~now:100.0
      ~origin:{ kind = Types.Authored; trace_id = "trace" }
      ~derivations:
        [ { rule_id = "same_rule"; premise_ids = [ Types.memory_id first ] }
        ; { rule_id = "same_rule"; premise_ids = [ Types.memory_id second ] }
        ]
  with
  | Error _ -> ()
  | Ok _ -> fail "duplicate rule identity was accepted"
;;

let test_snapshot_read_io_error_is_returned () =
  with_temp_keepers @@ fun keepers_dir ->
  let snapshot_path =
    Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper"
  in
  Fs_compat.mkdir_p (Filename.dirname snapshot_path);
  Unix.mkdir snapshot_path 0o700;
  match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" with
  | Error message ->
    check bool "read error contains path" true
      (String_util.contains_substring message snapshot_path)
  | Ok _ -> fail "snapshot read I/O error escaped the Result boundary"
;;

let test_recall_preserves_selected_facts_without_local_ranking () =
  with_temp_keepers @@ fun keepers_dir ->
  let prompt_dir = Filename.concat repo_root "config/prompts" in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir;
  let first = fact ~claim:"first memory" () in
  let second = fact ~claim:"second memory" () in
  ignore (write_snapshot ~keepers_dir ~facts:[ first; second ] ());
  let rendered =
    Masc.Keeper_memory_os_recall.render_context
      ~keepers_dir
      ~keeper_id:"keeper"
      ()
  in
  let first_at = Astring.String.find_sub ~sub:"first memory" rendered in
  let second_at = Astring.String.find_sub ~sub:"second memory" rendered in
  check bool "first selected fact recalled" true (Option.is_some first_at);
  check bool "second selected fact recalled" true (Option.is_some second_at);
  check bool "snapshot order preserved" true
    (match first_at, second_at with
     | Some first_at, Some second_at -> first_at < second_at
     | _ -> false)
;;

let test_recall_tracks_empty_unavailable_and_recovery () =
  with_temp_keepers @@ fun keepers_dir ->
  let render () = Masc.Keeper_memory_os_recall.render_context
    ~keepers_dir ~keeper_id:"keeper" () in
  let absent = render () in
  check bool "absent state is explicit" true (String.length absent > 0);
  check string "absent state is stable" absent (render ());
  ignore (write_snapshot ~keepers_dir ~facts:[fact ~claim:"selected current fact" ()] ());
  let present = render () in
  check bool "selected fact reaches recall" true
    (String_util.contains_substring present "selected current fact");
  let snapshot_path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" in
  let original = Fs_compat.load_file snapshot_path in
  Fs_compat.save_file snapshot_path "{ not json";
  let unavailable = render () in
  check bool "read failure explicitly preserves uncertainty" true
    (String_util.contains_substring unavailable "unverified");
  check bool "read failure differs from absence" true (unavailable <> absent);
  check string "failure is stable across ticks" unavailable (render ());
  Fs_compat.save_file snapshot_path original;
  check string "recovery restores exact original block" present (render ());
  ignore (write_snapshot ~keepers_dir ~facts:[] ());
  let empty = render () in
  check bool "cleared state explicitly withdraws prior facts" true
    (String_util.contains_substring empty "No ordinary facts are current");
  check bool "cleared state differs from unavailable" true (empty <> unavailable);
  check bool "cleared snapshot differs from absent snapshot" true (empty <> absent);
  check string "cleared state is stable across ticks" empty (render ())
;;

let test_recall_ignores_unchanged_snapshot_recommits () =
  with_temp_keepers @@ fun keepers_dir ->
  let render () = Masc.Keeper_memory_os_recall.render_context
    ~keepers_dir ~keeper_id:"keeper" () in
  let first = write_snapshot ~keepers_dir ~now:200.0 ~facts:[fact ~claim:"stable current fact" ()] () in
  let initial = render () in
  let second = write_snapshot ~keepers_dir ~now:400.0 ~facts:first.facts () in
  check bool "recommit advances durable revision" true (second.revision > first.revision);
  check bool "recommit advances durable update time" true (second.updated_at > first.updated_at);
  check string "same facts render identically after recommit" initial (render ());
  ignore (write_snapshot ~keepers_dir ~now:500.0 ~facts:[fact ~claim:"changed current fact" ()] ());
  check bool "changed fact changes model input" true (initial <> render ())
;;

let test_recall_does_not_hide_current_truth_behind_a_size_threshold () =
  with_temp_keepers @@ fun keepers_dir ->
  let prompt_dir = Filename.concat keepers_dir "prompts" in
  Unix.mkdir prompt_dir 0o755;
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir;
  ignore (write_snapshot ~keepers_dir ~facts:[ fact ~claim:(String.make 256 'y') () ] ());
  let rendered =
    Masc.Keeper_memory_os_recall.render_context
      ~keepers_dir
      ~keeper_id:"keeper"
      ()
  in
  check bool "large current truth reaches recall" true
    (String.length rendered > 0)
;;

(* The digest's header and overflow pointer are prompt fragments. Without the
   prompt files the fact rows and their ids still reach the keeper, and the
   header line names the fragment that is missing. *)
let test_digest_keeps_fact_rows_when_its_line_fragments_are_missing () =
  with_temp_keepers @@ fun keepers_dir ->
  let prompt_dir = Filename.concat keepers_dir "prompts" in
  Unix.mkdir prompt_dir 0o755;
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir;
  let kept = fact ~claim:"kept without prompt files" () in
  let digest =
    Masc.Keeper_memory_digest.compile ~keeper_id:"keeper" ~revision:1 ~facts:[ kept ]
  in
  check (list string) "fact stays inline" (fact_ids [ kept ]) digest.inline_memory_ids;
  check bool "claim is rendered" true
    (String_util.contains_substring digest.rendered "kept without prompt files");
  check bool "header line names the missing fragment" true
    (String_util.contains_substring
       digest.rendered
       Prompt_names.keeper_context_memory_os_recall_digest_header)
;;

(* A keeper that has worked for a while has more facts than the block holds.
   Conclusions derived long ago once filled it by themselves, and nothing the
   keeper had seen since reached a turn. A claim longer than the whole block
   must not do the same from the front. *)
let test_digest_gives_the_fact_seen_last_when_others_would_crowd_it_out () =
  let premise = fact ~claim:"premise" () in
  let bound = Masc.Keeper_memory_digest.max_rendered_bytes () in
  let claim_bytes = 300 in
  let old_conclusions =
    List.init (1 + (bound / claim_bytes)) (fun index ->
      derived_fact
        ~claim:(Printf.sprintf "old conclusion %d %s" index (String.make claim_bytes 'x'))
        [ { rule_id = "rule"; premise_ids = [ Types.memory_id premise ] } ])
  in
  let seen_after = { (fact ~claim:"seen after them" ()) with last_seen = 200.0 } in
  let longer_than_the_block =
    { (fact ~claim:(String.make bound 'y') ()) with last_seen = 300.0 }
  in
  let digest =
    Masc.Keeper_memory_digest.compile
      ~keeper_id:"keeper"
      ~revision:1
      ~facts:(old_conclusions @ [ seen_after; longer_than_the_block ])
  in
  check bool "the old conclusions alone fill the block" true
    (List.length digest.inline_memory_ids < List.length old_conclusions);
  check bool "a fact seen after them is in the block" true
    (List.mem (Types.memory_id seen_after) digest.inline_memory_ids);
  check bool "a claim longer than the block is left out" false
    (List.mem (Types.memory_id longer_than_the_block) digest.inline_memory_ids)
;;

(* Room for the overflow line is not taken from facts that fit without it: the
   newer of these two would be dropped for it. *)
let test_digest_shows_every_fact_when_they_fit_exactly () =
  let newer = { (fact ~claim:(String.make 300 'x') ()) with last_seen = 200.0 } in
  let older = { (fact ~claim:"y" ()) with category = Types.Fact } in
  let compile max_bytes =
    Masc.Keeper_memory_digest.compile_bounded ~max_bytes ~keeper_id:"keeper" ~revision:1
      ~facts:[ older; newer ]
  in
  let unbounded = compile (Masc.Keeper_memory_digest.max_rendered_bytes ()) in
  let exact = compile (String.length unbounded.rendered) in
  check (list string) "both facts, the newer first" (fact_ids [ newer; older ])
    exact.inline_memory_ids
;;

let six_long_facts () =
  List.init 6 (fun index ->
    fact ~claim:(Printf.sprintf "claim %d %s" index (String.make 60 'x')) ())
;;

(* For a registry state in which the overflow pointer does not render. The
   line it leaves is longer than the default wording. The sweep moves the
   bound across every position relative to the end of a fact row: the digest
   stays within it, and the count of facts left out still reaches the keeper. *)
let check_bound_and_omitted_count_at_every_row_offset facts =
  List.iter
    (fun max_bytes ->
       let digest =
         Masc.Keeper_memory_digest.compile_bounded ~max_bytes ~keeper_id:"keeper" ~revision:1 ~facts
       in
       let omitted = List.length facts - List.length digest.inline_memory_ids in
       if omitted <= 0 then failf "bound %d left no fact out" max_bytes;
       if String.length digest.rendered > max_bytes
       then failf "bound %d exceeded: %d bytes" max_bytes (String.length digest.rendered);
       if not
            (String_util.contains_substring
               digest.rendered
               (Printf.sprintf "omitted=%d" omitted))
       then failf "bound %d lost the omitted count %d" max_bytes omitted)
    (List.init 60 (fun step -> 400 + (step * 5)))
;;

(* An epoch without facts has one line under its header: the empty-state
   sentence, or the line a missing fragment leaves. For the registry state the
   caller pinned, that line stays when it ends at the bound and is left out
   when the bound is one byte less. *)
let check_empty_epoch_line_is_kept_only_within_the_bound () =
  let compile max_bytes =
    Masc.Keeper_memory_digest.compile_bounded ~max_bytes ~keeper_id:"keeper" ~revision:1 ~facts:[]
  in
  let unbounded = compile (Masc.Keeper_memory_digest.max_rendered_bytes ()) in
  let both_lines = String.length unbounded.rendered in
  check bool "an empty epoch has a line under its header" true
    (String.contains unbounded.rendered '\n');
  check int "a line that ends at the bound stays" both_lines
    (String.length (compile both_lines).rendered);
  let logged_before = (Log.Ring.bounds ()).total - 1 in
  let one_short = (compile (both_lines - 1)).rendered in
  check bool "one byte less leaves the header alone" false (String.contains one_short '\n');
  check bool "the log names the fragment whose line was left out" true
    (List.exists
       (fun (entry : Log.Ring.entry) ->
          String_util.contains_substring
            entry.message
            Prompt_names.keeper_context_memory_os_recall_ordinary_empty)
       (Log.Ring.recent ~since_seq:logged_before ()));
  check bool "the header still carries the revision" true
    (String_util.contains_substring one_short "revision=1")
;;

let test_digest_bound_and_omitted_count_survive_missing_line_fragments () =
  with_temp_keepers @@ fun keepers_dir ->
  let prompt_dir = Filename.concat keepers_dir "prompts" in
  Unix.mkdir prompt_dir 0o755;
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir;
  check_bound_and_omitted_count_at_every_row_offset (six_long_facts ());
  check_empty_epoch_line_is_kept_only_within_the_bound ()
;;

(* The hash in the header covers the wording of the digest's own lines, so two
   digests of one snapshot that differ in bytes never show the same hash. An
   override that leaves a required placeholder out does not render: the count
   and the digest's identity still reach the keeper, and the reserve is taken
   for the line that is sent, at every position of the bound. *)
let test_digest_hash_follows_the_wording_of_its_lines () =
  let prompt_dir = Filename.concat repo_root "config/prompts" in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir;
  let more = Prompt_names.keeper_context_memory_os_recall_digest_more in
  let header = Prompt_names.keeper_context_memory_os_recall_digest_header in
  let facts = six_long_facts () in
  let compile () =
    Masc.Keeper_memory_digest.compile_bounded ~max_bytes:700 ~keeper_id:"keeper" ~revision:1 ~facts
  in
  Fun.protect
    ~finally:(fun () ->
      Prompt_registry.clear_prompt_override more;
      Prompt_registry.clear_prompt_override header)
  @@ fun () ->
  let shipped = compile () in
  require_ok (Prompt_registry.set_override more "- ... ({{omitted}} more; search memory)");
  let reworded = compile () in
  check bool "the reworded line is in the digest" true
    (String_util.contains_substring reworded.rendered "more; search memory)");
  check bool "a reworded line gives the digest another hash" true
    (not (String.equal shipped.digest_sha256 reworded.digest_sha256));
  require_ok (Prompt_registry.set_override more "- ... (more; search memory)");
  check_bound_and_omitted_count_at_every_row_offset facts;
  let without_count = compile () in
  require_ok (Prompt_registry.set_override more "- ... (some facts are not listed)");
  let also_without_count = compile () in
  check string "two wordings that leave the same line give the same digest"
    without_count.rendered
    also_without_count.rendered;
  check string "and the same hash"
    without_count.digest_sha256
    also_without_count.digest_sha256;
  Prompt_registry.clear_prompt_override more;
  check string "the shipped wording gives the shipped hash again"
    shipped.digest_sha256
    (compile ()).digest_sha256;
  require_ok
    (Prompt_registry.set_override header "Digest of {{fact_count}} facts, {{derived_count}} derived:");
  let without_identity = compile () in
  check bool "a header override without the revision and hash placeholders keeps both" true
    (String_util.contains_substring without_identity.rendered "revision=1"
     && String_util.contains_substring
          without_identity.rendered
          ("sha256=" ^ String.sub without_identity.digest_sha256 0 12))
;;

let test_empty_digest_stays_within_its_bound () =
  let prompt_dir = Filename.concat repo_root "config/prompts" in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir;
  check_empty_epoch_line_is_kept_only_within_the_bound ()
;;

(* The registry raises when a prompt file is there and cannot be opened. The
   reading takes that as the reason its lines give: the digest still compiles
   with its fact row and its revision, and names the fragment it could not
   read. An absent file is another reason, so it shows another hash. *)
let test_digest_survives_a_prompt_file_that_cannot_be_opened () =
  (* Root bypasses this OS permission check; do not count it as exercised. *)
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_temp_keepers @@ fun keepers_dir ->
  let prompt_dir = Filename.concat keepers_dir "prompts" in
  Unix.mkdir prompt_dir 0o755;
  let copy = Filename.concat prompt_dir "keeper.md" in
  Out_channel.with_open_bin copy (fun channel ->
    Out_channel.output_string
      channel
      (In_channel.with_open_bin
         (Filename.concat repo_root "config/prompts/keeper.md")
         In_channel.input_all));
  (* Pinning scans the file and empties the registry's file cache, so the
     next reading opens the file. *)
  Prompt_registry.set_markdown_dir prompt_dir;
  let header = Prompt_names.keeper_context_memory_os_recall_digest_header in
  let compile () =
    Masc.Keeper_memory_digest.compile
      ~keeper_id:"keeper"
      ~revision:1
      ~facts:[ fact ~claim:"kept beside an unopened file" () ]
  in
  let unopened = with_denied_mode copy 0o000 compile in
  check bool "the header line names the fragment it could not read" true
    (String_util.contains_substring unopened.rendered header);
  check bool "the revision still reaches the keeper" true
    (String_util.contains_substring unopened.rendered "revision=1");
  check bool "the fact row is rendered" true
    (String_util.contains_substring unopened.rendered "kept beside an unopened file");
  let opened = compile () in
  check bool "the file renders its wording once it opens" false
    (String_util.contains_substring opened.rendered header);
  Sys.remove copy;
  let absent = compile () in
  check bool "an absent file leaves the line of a missing fragment" true
    (String_util.contains_substring absent.rendered header);
  check bool "an unopened file and an absent one give different hashes" true
    (not (String.equal unopened.digest_sha256 absent.digest_sha256))
;;

let test_explicit_keepers_dirs_do_not_cross_contaminate () =
  with_temp_keepers @@ fun first_dir ->
  with_temp_keepers @@ fun second_dir ->
  let first = fact ~claim:"first workspace" () in
  let second = fact ~claim:"second workspace" () in
  ignore (write_snapshot ~keepers_dir:first_dir ~facts:[ first ] ());
  ignore (write_snapshot ~keepers_dir:second_dir ~facts:[ second ] ());
  let read dir =
    Current.read_for_keepers_dir ~keepers_dir:dir ~keeper_id:"keeper"
    |> require_ok
    |> require_some
  in
  check
    (list string)
    "first workspace remains isolated"
    (fact_ids [ first ])
    (fact_ids (read first_dir).facts);
  check
    (list string)
    "second workspace remains isolated"
    (fact_ids [ second ])
    (fact_ids (read second_dir).facts)
;;

(* Memory OS snapshots and commit log live in the config keepers directory,
   outside the runtime directory the purge already removes: without plan
   entries a purged keeper leaks them to a later keeper with the same name. *)
let test_purge_plan_removes_memory_sidecars () =
  let module Shutdown = Masc.Keeper_shutdown_types in
  let context = { Shutdown.requested_name = "keeper" } in
  let plan = Shutdown.dashboard_purge_artifact_plan ~keeper_name:"keeper" context in
  let contains artifact = List.exists (fun entry -> entry = artifact) plan in
  check bool "plan removes the fact snapshot" true
    (contains Shutdown.Keeper_memory_current_artifact);
  check bool "plan removes the source-bound snapshot" true
    (contains Shutdown.Keeper_memory_source_current_artifact);
  check bool "plan removes the working context recall index" true
    (contains Shutdown.Keeper_working_context_recall_artifact);
  check bool "plan removes the working context" true
    (contains Shutdown.Keeper_working_context_artifact);
  check bool "plan removes the commit log" true (contains Shutdown.Keeper_memory_log_artifact);
  check bool "plan removes the commit log's lock" true
    (contains Shutdown.Keeper_memory_log_lock_artifact);
  check bool "plan removes the writer's lock" true
    (contains Shutdown.Keeper_memory_writer_lock_artifact);
  check bool "plan removes the memory events sidecar" true
    (contains Shutdown.Keeper_memory_events_artifact)
;;

(* Provenance rides the basis: an observed fact says where it was read.
   The wire keeps {"kind":"observed"} for transcript facts, so every existing
   snapshot still decodes, and adds a board object only when a Board post is
   named. The ids are checked against the Board id grammar, not for existence:
   whether the post still exists is a reader's question. *)
let test_board_provenance_survives_the_wire () =
  let round_trip fact =
    match Types.fact_of_json (Types.fact_to_json fact) with
    | Ok decoded -> decoded
    | Error error -> failf "fact did not decode: %s" (Types.wire_error_to_string error)
  in
  let transcript = fact () in
  check
    bool
    "transcript basis serializes as the bare observed object"
    true
    (Types.basis_to_json transcript.basis
     = `Assoc [ Types.wire_field_kind, `String "observed" ]);
  check bool "transcript round trip" true ((round_trip transcript).basis = transcript.basis);
  let post = board_fact "p-0123456789abcdef0123456789abcdef" in
  check bool "post round trip" true ((round_trip post).basis = post.basis);
  let comment =
    board_fact ~comment_id:"c-0123456789abcdef0123456789abcdef" "p-0123456789abcdef0123456789abcdef"
  in
  check bool "comment round trip" true ((round_trip comment).basis = comment.basis);
  check
    bool
    "memory identity is the claim bytes, not the provenance"
    true
    (String.equal (Types.memory_id post) (Types.memory_id (fact ~claim:"board claim" ())))
;;

let test_board_provenance_rejects_bad_ids () =
  let rejects label json =
    match Types.basis_of_json json with
    | Ok _ -> failf "%s: decoded a basis the Board would not accept" label
    | Error _ -> ()
  in
  rejects
    "blank post id"
    (`Assoc
       [ Types.wire_field_kind, `String "observed"
       ; Types.wire_field_board, `Assoc [ Types.wire_field_post_id, `String "" ]
       ]);
  rejects
    "post id with a space"
    (`Assoc
       [ Types.wire_field_kind, `String "observed"
       ; Types.wire_field_board, `Assoc [ Types.wire_field_post_id, `String "p-1 2" ]
       ]);
  rejects
    "unknown field inside the board object"
    (`Assoc
       [ Types.wire_field_kind, `String "observed"
       ; ( Types.wire_field_board
         , `Assoc
             [ Types.wire_field_post_id, `String "p-0123456789abcdef0123456789abcdef"
             ; "author", `String "alder"
             ] )
       ]);
  rejects
    "board object on a derived basis"
    (`Assoc
       [ Types.wire_field_kind, `String "derived"
       ; Types.wire_field_board, `Assoc [ Types.wire_field_post_id, `String "p-1" ]
       ]);
  match
    Types.board_ref_of_ids
      ~post_id:"p-0123456789abcdef0123456789abcdef"
      ~comment_id:(Some "not a comment id")
  with
  | Ok _ -> fail "a comment id the Board would not accept was decoded"
  | Error _ -> ()
;;

let test_board_reference_outranks_transcript_on_merge () =
  let post = "p-0123456789abcdef0123456789abcdef" in
  let transcript = (fact ()).basis in
  let board = (board_fact post).basis in
  check bool "transcript then board keeps the board" true
    (Current.merge_basis transcript board = board);
  check bool "board then transcript keeps the board" true
    (Current.merge_basis board transcript = board);
  let other = (board_fact "p-fedcba9876543210fedcba9876543210").basis in
  check bool "two board references to different posts keep the first" true
    (Current.merge_basis board other = board);
  let comment =
    (board_fact ~comment_id:"c-0123456789abcdef0123456789abcdef" post).basis
  in
  check bool "a comment under the same post replaces the bare post" true
    (Current.merge_basis board comment = comment);
  check bool "a bare post does not replace a comment under it" true
    (Current.merge_basis comment board = comment);
  check bool "an observation outranks a derivation" true
    (Current.merge_basis
       board
       (Types.Derived [ { rule_id = "r"; premise_ids = [ Types.memory_id (fact ()) ] } ])
     = board)
;;

let test_dynamic_category_roundtrip () =
  let category = match Types.category_of_string "architecture_decision" with
    | Some category -> category
    | None -> fail "new category rejected" in
  with_temp_keepers @@ fun keepers_dir ->
  let row = { (fact ()) with category } in
  ignore (write_snapshot ~keepers_dir ~facts:[row] ());
  (match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:"keeper" with
   | Ok (Some {Current.facts = [stored]; _}) ->
     check string "persisted category retains its name" "architecture_decision"
       (Types.category_to_string stored.category);
     check string "category does not alter memory identity"
       (Types.memory_id (fact ())) (Types.memory_id stored)
   | Ok _ -> fail "stored fact missing"
   | Error detail -> fail detail);
  List.iter (fun raw ->
    check bool ("malformed category rejected: " ^ raw) true
      (Types.category_of_string raw = None))
    [""; "_topic"; "topic_"; "two__words"; "topic-name"; "topic\n"; "1topic"; "Topic";
     "all"; "source"; "dropped"]
;;

let () =
  run
    "keeper_memory_os_current"
    [ ( "dynamic categories"
      , [ test_case "new category survives persistence" `Quick test_dynamic_category_roundtrip ] )
    ; ( "snapshot sampling"
      , [ test_case "changing membership ends at the first conclusive sample" `Quick
            test_snapshot_read_attempts
        ; test_case "handed-off snapshot read joins then observes cancellation" `Quick
            (in_memory_read_eio test_cancel_during_snapshot_read) ] )
    ; ( "snapshot read failures"
      , List.map (fun (name, test) -> test_case name `Quick (with_memory_read_fs None test))
          snapshot_read_cases )
    ; ( "snapshot read failures Eio"
      , List.map (fun (name, test) -> test_case name `Quick (in_memory_read_eio test))
          snapshot_read_cases )
    ; ( "current snapshot"
      , [ test_case
            "derivation contract canonicalizes premise sets"
            `Quick
            test_derivation_contract_canonicalizes_sets_and_rejects_duplicate_rules
        ; test_case
            "memory id is exact claim derived state"
            `Quick
            test_memory_id_is_exact_claim_derived_state
        ; test_case
            "snapshot read I/O error is returned"
            `Quick
            test_snapshot_read_io_error_is_returned
        ; test_case
            "recall preserves selected facts and order"
            `Quick
            test_recall_preserves_selected_facts_without_local_ranking
        ; test_case
            "recall tracks absence withdrawal failure and recovery"
            `Quick
            test_recall_tracks_empty_unavailable_and_recovery
        ; test_case "recall ignores unchanged snapshot recommits" `Quick
            test_recall_ignores_unchanged_snapshot_recommits
        ; test_case
            "digest hash follows the wording of its lines"
            `Quick
            test_digest_hash_follows_the_wording_of_its_lines
        ; test_case
            "empty digest stays within its bound"
            `Quick
            test_empty_digest_stays_within_its_bound
        ; test_case
            "recall has no size threshold"
            `Quick
            test_recall_does_not_hide_current_truth_behind_a_size_threshold
        ; test_case
            "digest keeps fact rows when its line fragments are missing"
            `Quick
            test_digest_keeps_fact_rows_when_its_line_fragments_are_missing
        ; test_case
            "digest gives the fact seen last when others would crowd it out"
            `Quick
            test_digest_gives_the_fact_seen_last_when_others_would_crowd_it_out
        ; test_case
            "digest shows every fact when they fit exactly"
            `Quick
            test_digest_shows_every_fact_when_they_fit_exactly
        ; test_case
            "digest bound and omitted count survive missing line fragments"
            `Quick
            test_digest_bound_and_omitted_count_survive_missing_line_fragments
        ; test_case
            "digest survives a prompt file that cannot be opened"
            `Quick
            test_digest_survives_a_prompt_file_that_cannot_be_opened
        ; test_case
            "board provenance survives the wire"
            `Quick
            test_board_provenance_survives_the_wire
        ; test_case
            "board provenance rejects ids the Board would not accept"
            `Quick
            test_board_provenance_rejects_bad_ids
        ; test_case
            "a board reference outranks the transcript on re-observation"
            `Quick
            test_board_reference_outranks_transcript_on_merge
        ; test_case
            "explicit keepers dirs stay isolated"
            `Quick
            test_explicit_keepers_dirs_do_not_cross_contaminate
        ; test_case
            "source snapshot rejects out-of-range RFC 3339 timestamps"
            `Quick
            test_source_snapshot_rejects_out_of_range_timestamps
        ; test_case
            "ordinary read survives concurrent first-snapshot creation"
            `Quick
            test_ordinary_read_survives_concurrent_first_snapshot_creation
        ; test_case
            "purge plan removes memory sidecars"
            `Quick
            test_purge_plan_removes_memory_sidecars
        ] )
    ]
;;
