(* A workspace whose authorization log and external store do not agree, on real
   files: what [masc auth status] finds, and what [masc auth recover] and
   [masc auth forget] leave for the next start. Every case takes the
   installation of [Masc_test_rbac_fixture] apart the way a person does: a
   folder that moves, a backup that comes back, a file that is gone. The config
   directory is that of the fixture, so no case reads or writes a file of the
   operator. *)

module C = Authz_external_store.Change
module F = Masc_test_rbac_fixture
module Files = Authz_recovery_files
module I = Authz_install_record
module L = Authz_log
module R = Authz_record
module Read = Authz_boot_mode_read
module S = Authz_external_store
module Session = Authz_browser_session
module Subject = Authz_records.Subject
module Z = Authz_zone

let must to_string = function
  | Ok value -> value
  | Error error -> Alcotest.fail (to_string error)
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let write_file path text =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let boot (t : F.t) ~base_path = Read.boot ~base_path ~config_dir:(Some t.config_dir)

let check_stays_down t ~base_path =
  match boot t ~base_path with
  | Error (_ : string * string list) -> ()
  | Ok (Read.Multi_account _ | Read.Needs_auto_bootstrap _) -> Alcotest.fail "a server starts"
;;

(* The zone that a server opens on the two files. *)
let start (t : F.t) ~base_path =
  match boot t ~base_path with
  | Ok (Read.Multi_account booted) ->
    must
      Z.open_error_to_string
      (Z.open_at_start
         ~changes:None
         ~now_ms:t.now_ms
         ~log_path:(L.path_of_base_path ~base_path)
         ~store_path:(Read.multi_account_external_store booted))
  | Ok (Read.Needs_auto_bootstrap _) -> Alcotest.fail "the workspace reads as an empty one"
  | Error (first, rest) -> Alcotest.fail (String.concat "; " (first :: rest))
;;

let state zone = (Z.snapshot zone).Z.state

let signed_in (t : F.t) zone cookie =
  let trusted = must Z.uncertain_detail (Z.read zone) in
  Result.is_ok (Session.authenticate trusted ~now_ms:(t.now_ms ()) cookie)
;;

let survey (t : F.t) ~base_path =
  must Fun.id (Files.survey ~base_path ~config_dir:(Some t.config_dir))
;;

let disagreement t ~base_path =
  match (survey t ~base_path).Files.situation with
  | Files.Disagree found -> found
  | Files.Agree | Files.Nothing_yet | Files.Log_gone | Files.Log_broken _ | Files.Turned_off ->
    Alcotest.fail "the two files should disagree"
;;

let head_of (found : Files.disagreement) = R.head_hash found.recovery.Authz_recovery.head

let recover ?accepted found =
  match Files.recover found ~accepted with
  | Ok store -> (store : I.Store_path.t :> string)
  | Error Files.Not_confirmed -> Alcotest.fail "a person was asked"
  | Error (Files.Another_head (_ : R.Hash.t)) -> Alcotest.fail "the head was refused"
  | Error (Files.Not_made detail | Files.Not_synced detail) -> Alcotest.fail detail
;;

let commit zone ~by ~kind body =
  let (_ : Z.committed) =
    must
      Z.error_detail
      (Z.commit
         zone
         { Z.author = Authz_records.Author.Authenticated (Authz_types.Principal.Human by)
         ; kind
         ; body = must Authz_body.error_to_string body
         })
  in
  ()
;;

let disable zone ~by user_id =
  commit
    zone
    ~by
    ~kind:R.Kind.Principal
    (Authz_principal_event.to_body (Authz_principal_event.Disabled { user_id }))
;;

let reduction event subject = C.Authz { event; subject }
let person user_id = Subject.Principal (Authz_types.Principal.Human user_id)
let blocks zone = List.length (state zone).Authz_state.revocation_pending

let digest digit =
  match R.Hash.of_hex (String.make 64 digit) with
  | Some digest -> digest
  | None -> Alcotest.fail "the fixture digest was refused"
;;

(* Writes an install record for [base_path] that names the store at [path]. *)
let record_store (t : F.t) ~base_path path =
  must
    I.write_error_to_string
    (I.write
       (must I.locate_error_to_string (I.locate ~config_dir:(Some t.config_dir) ~base_path))
       ~external_store:(must I.Store_path.problem_to_string (I.Store_path.of_string path)))
;;

(* What a server wrote to its store at [path] before it died. *)
let append_to_store path entries =
  let store, (_ : S.State.t), (_ : S.recovered) =
    must
      (S.open_error_to_string S.violation_to_string)
      (S.open_at_start ~path ~init:S.State.empty ~step:S.apply)
  in
  match S.with_writer store (fun writer (_ : S.State.t) -> S.append writer entries) with
  | Ok (Ok (_ : S.State.t)) -> ()
  | Ok (Error error) -> Alcotest.fail (S.append_error_to_string error)
  | Error { S.path; reason } -> Alcotest.failf "%s: %s" path reason
;;

(* ---- a log that a store shows to be the newest ---- *)

(* The install record is found by the path, so the new path has none. The store
   of the log is still on the computer: nobody is asked, and everybody keeps
   what they had. *)
let moved_workspace () =
  F.with_fixture_eio (fun t ->
    let moved = Filename.concat t.root "moved" in
    let old_store = read_file t.store_path in
    Unix.rename t.base_path moved;
    check_stays_down t ~base_path:moved;
    let (_ : string) = recover (disagreement t ~base_path:moved) in
    let zone = start t ~base_path:moved in
    Alcotest.(check bool) "the Admin is still signed in" true (signed_in t zone t.admin_session);
    Alcotest.(check bool) "and so is the Member" true (signed_in t zone t.worker_session);
    Alcotest.(check string) "the old store is as it was" old_store (read_file t.store_path))
;;

(* The folder moved, a server ran at the new path and an Admin stopped a
   person. A backup from the day of the move agrees with the store of the old
   path. The store of the new path knows more, so the old one shows nothing. It
   shows nothing either when the newer store is gone: the install record still
   names it. *)
let older_store_does_not_vouch () =
  F.with_fixture_eio (fun t ->
    let moved = Filename.concat t.root "moved" in
    Unix.rename t.base_path moved;
    let newer = recover (disagreement t ~base_path:moved) in
    let log = L.path_of_base_path ~base_path:moved in
    let backup = read_file log in
    disable (start t ~base_path:moved) ~by:t.admin_user_id t.worker_user_id;
    write_file log backup;
    let found = disagreement t ~base_path:moved in
    Alcotest.(check bool)
      "a store agrees with the backup"
      true
      (List.exists
         (fun ((_ : Authz_recovery.store), verdict) ->
           match verdict with
           | Authz_recovery.Agrees -> true
           | Authz_recovery.Disagrees _ -> false)
         found.recovery.Authz_recovery.compared);
    Alcotest.(check bool) "a person is asked" true (Option.is_none found.newest);
    Sys.remove newer;
    Alcotest.(check bool)
      "and still is without the newer store"
      true
      (Option.is_none (disagreement t ~base_path:moved).Files.newest))
;;

(* As above, but what the backup lost is a sign-in, which takes no answer, and
   the server died with the next change open. The newer store answered nothing
   that the log does not have. Its open intent follows a record that is gone,
   and that alone shows that the log was longer. *)
let open_intent_shows_a_longer_log () =
  F.with_fixture_eio (fun t ->
    let moved = Filename.concat t.root "moved" in
    Unix.rename t.base_path moved;
    let newer = recover (disagreement t ~base_path:moved) in
    let log = L.path_of_base_path ~base_path:moved in
    let backup = read_file log in
    let zone = start t ~base_path:moved in
    let (_ : Session.Cookie.t) =
      must
        Authz_write.error_to_string
        (Session.issue
           zone
           ~user_id:t.worker_user_id
           ~draw:t.login_routes.Login_routes.draw
           ~replaces:None)
    in
    append_to_store
      newer
      [ S.Intent_pending
          { S.previous_record_hash = R.head_hash (Z.snapshot zone).Z.head
          ; intended_next_record_digest = digest 'c'
          ; change = reduction C.Disable (person t.worker_user_id)
          }
      ];
    write_file log backup;
    Alcotest.(check bool)
      "a person is asked"
      true
      (Option.is_none (disagreement t ~base_path:moved).Files.newest))
;;

(* A store that does not read may be of this workspace and know more. *)
let unread_store_is_not_passed_over () =
  F.with_fixture_eio (fun t ->
    let other = Filename.concat t.root "other"
    and moved = Filename.concat t.root "moved"
    and broken = Filename.concat (Filename.dirname t.store_path) "broken.jsonl" in
    Unix.mkdir other 0o700;
    write_file broken "not an entry\n";
    record_store t ~base_path:other broken;
    Unix.rename t.base_path moved;
    let found = disagreement t ~base_path:moved in
    Alcotest.(check bool) "a person is asked" true (Option.is_none found.newest);
    let (_ : string) = recover ~accepted:(head_of found) found in
    let (_ : Z.t) = start t ~base_path:moved in
    ())
;;

(* ---- a log that a person vouches for ---- *)

let lost_store () =
  F.with_fixture_eio (fun t ->
    let base_path = t.base_path in
    Sys.remove t.store_path;
    let found = disagreement t ~base_path in
    let head = head_of found in
    (match Files.recover found ~accepted:None with
     | Error Files.Not_confirmed -> ()
     | Ok _ | Error (Files.Another_head _ | Files.Not_made _ | Files.Not_synced _) ->
       Alcotest.fail "a log that nobody vouched for was taken");
    (match Files.recover found ~accepted:(Some R.Hash.genesis) with
     | Error (Files.Another_head shown) when R.Hash.equal shown head -> ()
     | Ok _ | Error (Files.Not_confirmed | Files.Another_head _ | Files.Not_made _ | Files.Not_synced _)
       -> Alcotest.fail "another log than the one a person saw was taken");
    check_stays_down t ~base_path;
    let (_ : string) = recover ~accepted:head found in
    Alcotest.(check bool)
      "the Admin is still signed in"
      true
      (signed_in t (start t ~base_path) t.admin_session))
;;

(* The backup does not know that a person was stopped, and the store does. The
   person stays stopped, until an Admin stops them again in this log. *)
let restored_backup () =
  F.with_fixture_eio (fun t ->
    let base_path = t.base_path
    and by = t.admin_user_id in
    let backup = read_file t.log_path in
    let late =
      must
        Authz_write.error_to_string
        (Session.issue t.zone ~user_id:by ~draw:t.login_routes.Login_routes.draw ~replaces:None)
      |> Session.Cookie.session_id
    in
    must Authz_write.error_to_string (Session.sign_out t.zone ~user_id:by late);
    disable t.zone ~by t.worker_user_id;
    write_file t.log_path backup;
    check_stays_down t ~base_path;
    let found = disagreement t ~base_path in
    let shown = List.map C.to_string in
    Alcotest.(check (list string))
      "stays blocked"
      (shown [ reduction C.Disable (person t.worker_user_id) ])
      (shown found.recovery.Authz_recovery.kept);
    Alcotest.(check (list string))
      "a session that the backup does not have"
      (shown [ reduction C.Revoke (Subject.Session late) ])
      (shown found.recovery.Authz_recovery.dropped);
    let (_ : string) = recover ~accepted:(head_of found) found in
    let surveyed, (_ : L.tail) = must Fun.id (survey t ~base_path).Files.log in
    Alcotest.(check bool)
      "the survey does not count the stopped person among those who act"
      false
      (Authz_state.acts surveyed.Authz_recovery.state t.worker_user_id);
    let zone = start t ~base_path in
    Alcotest.(check bool)
      "the stopped person does not act"
      false
      (Authz_state.acts (state zone) t.worker_user_id);
    Alcotest.(check bool) "nor does their session" false (signed_in t zone t.worker_session);
    disable zone ~by t.worker_user_id;
    let zone = start t ~base_path in
    Alcotest.(check int) "stopping them again closes the block" 0 (blocks zone);
    Alcotest.(check bool)
      "and they stay stopped"
      false
      (Authz_state.acts (state zone) t.worker_user_id))
;;

(* A person became an Admin after the backup and was one no more before it came
   back. The log that is back knows them as a Member, and the store holds the
   revocation. Another Admin makes it again, and the Member acts. *)
let lost_time_as_an_admin () =
  F.with_fixture_eio (fun t ->
    let base_path = t.base_path
    and user_id = t.worker_user_id in
    let assignment zone event =
      commit zone ~by:t.admin_user_id ~kind:R.Kind.Admin_assignment (Authz_admin_event.to_body event)
    in
    let revoked = Authz_admin_event.Revoked { user_id; cause = Authz_admin_event.Operational } in
    let backup = read_file t.log_path in
    assignment t.zone (Authz_admin_event.Granted { user_id });
    assignment t.zone revoked;
    write_file t.log_path backup;
    let found = disagreement t ~base_path in
    let store = recover ~accepted:(head_of found) found in
    let zone = start t ~base_path in
    Alcotest.(check bool)
      "the person does not act"
      false
      (Authz_state.acts (state zone) user_id);
    assignment zone revoked;
    Alcotest.(check bool) "they act again" true (Authz_state.acts (state zone) user_id);
    Alcotest.(check bool)
      "and not as an Admin"
      false
      (Authz_state.acts_as_admin (state zone) user_id);
    (* No store says any more which block that record closed. *)
    List.iter Sys.remove [ store; t.store_path ];
    let found = disagreement t ~base_path in
    let (_ : string) = recover ~accepted:(head_of found) found in
    Alcotest.(check bool)
      "also after a new store is made from the log alone"
      true
      (Authz_state.acts (state (start t ~base_path)) user_id))
;;

(* A permission set takes away what the role gives. A log that went back to
   before a person was given one does not start, and that person does nothing
   until the set is attached again. *)
let lost_attachment () =
  F.with_fixture_eio (fun t ->
    let base_path = t.base_path
    and admin = t.admin_user_id
    and user_id = t.worker_user_id in
    let written result = must Authz_write.error_to_string result in
    let set =
      written
        (Authz_permission_set.create
           t.zone
           ~admin
           ~draw:t.login_routes.Login_routes.draw
           { Authz_permission_set_event.name =
               must
                 Authz_permission_set_event.Name.error_to_string
                 (Authz_permission_set_event.Name.of_string "read only")
           ; permissions = Authz_permission_set_event.Permissions.of_list [ Masc_domain.CanReadState ]
           ; scope =
               { Authz_permission_set_event.runtimes = Authz_types.Runtime_scope.all
               ; allowed_effects = Authz_types.Effect_scope.all
               }
           })
    in
    let backup = read_file t.log_path in
    written (Authz_permission_set.attach t.zone ~admin ~user_id set);
    write_file t.log_path backup;
    check_stays_down t ~base_path;
    let found = disagreement t ~base_path in
    let (_ : string) = recover ~accepted:(head_of found) found in
    let zone = start t ~base_path in
    Alcotest.(check bool)
      "the person who was narrowed does not act"
      false
      (Authz_state.acts (state zone) user_id);
    written (Authz_permission_set.attach zone ~admin ~user_id set);
    Alcotest.(check bool) "they act again" true (Authz_state.acts (state zone) user_id);
    Alcotest.(check bool)
      "inside the set"
      true
      (Option.is_some
         (Authz_permission_set_state.held_by (state zone).Authz_state.permission_sets user_id)))
;;

(* A revocation that was written to the store and never reached the log. *)
let give_up (t : F.t) reductions =
  let previous_record_hash = R.head_hash (Z.snapshot t.zone).Z.head in
  append_to_store
    t.store_path
    (List.concat_map
       (fun (intended_next_record_digest, change) ->
         let intent = { S.previous_record_hash; intended_next_record_digest; change } in
         [ S.Intent_pending intent; S.Aborted_intent intent ])
       reductions)
;;

(* The records that closed or lifted a block name it, and the block itself was
   only in the store. The log is read without it. *)
let blocks_that_ended_before_the_store_was_lost () =
  F.with_fixture_eio (fun t ->
    let base_path = t.base_path in
    let session = Session.Cookie.session_id t.admin_session in
    let lifted = digest 'a'
    and closed = digest 'b' in
    let (_ : Z.committed) = must Z.error_detail (F.grant_worker_admin t) in
    give_up
      t
      [ lifted, reduction C.Disable (person t.player_user_id)
      ; closed, reduction C.Revoke (Subject.Session session)
      ];
    let zone = start t ~base_path in
    Alcotest.(check int) "both stand" 2 (blocks zone);
    commit
      zone
      ~by:t.worker_user_id
      ~kind:R.Kind.Revocation_cancel
      (Authz_cancel_event.to_body
         { Authz_cancel_event.aborted = lifted; subject = person t.player_user_id });
    must
      Authz_write.error_to_string
      (Session.sign_out zone ~user_id:t.admin_user_id session);
    Alcotest.(check int) "both ended" 0 (blocks zone);
    Sys.remove t.store_path;
    let found = disagreement t ~base_path in
    let (_ : string) = recover ~accepted:(head_of found) found in
    let zone = start t ~base_path in
    Alcotest.(check int) "no block comes back" 0 (blocks zone);
    Alcotest.(check bool)
      "the person whose block was lifted acts"
      true
      (Authz_state.acts (state zone) t.player_user_id);
    Alcotest.(check bool)
      "the session that ended does not"
      false
      (signed_in t zone t.admin_session))
;;

(* ---- what no store helps ---- *)

let broken_log () =
  F.with_fixture_eio (fun t ->
    write_file t.log_path (read_file t.log_path ^ "{}\n");
    let found = survey t ~base_path:t.base_path in
    (match found.Files.situation with
     | Files.Log_broken _ -> ()
     | Files.Agree | Files.Nothing_yet | Files.Disagree _ | Files.Log_gone | Files.Turned_off ->
       Alcotest.fail "a line that is no record was read");
    match Files.forget found ~with_store:true with
    | Error Files.Log_is_there -> ()
    | Ok () | Error (Files.Not_forgotten _) -> Alcotest.fail "a log that a backup can mend was forgotten")
;;

(* A store in the workspace is in every backup of it, and goes back with it. *)
let store_inside_the_workspace () =
  F.with_fixture_eio (fun t ->
    let config_dir = Filename.concat t.base_path "config" in
    let found = must Fun.id (Files.survey ~base_path:t.base_path ~config_dir:(Some config_dir)) in
    match found.Files.situation with
    | Files.Disagree found ->
      (match Files.recover found ~accepted:(Some (head_of found)) with
       | Error (Files.Not_made _) ->
         Alcotest.(check bool) "nothing was made" false (Sys.file_exists config_dir)
       | Ok _ | Error (Files.Not_confirmed | Files.Another_head _ | Files.Not_synced _) ->
         Alcotest.fail "the store was put into the workspace")
    | Files.Agree | Files.Nothing_yet | Files.Log_gone | Files.Log_broken _ | Files.Turned_off ->
      Alcotest.fail "the two files should disagree")
;;

(* ---- a place whose log is gone ---- *)

let forget t ~base_path ~with_store =
  match Files.forget (survey t ~base_path) ~with_store with
  | Ok () ->
    (match boot t ~base_path with
     | Ok (Read.Needs_auto_bootstrap _) -> ()
     | Ok (Read.Multi_account _) | Error (_ : string * string list) ->
       Alcotest.fail "the place is not free for a new workspace")
  | Error Files.Log_is_there -> Alcotest.fail "the log is gone"
  | Error (Files.Not_forgotten detail) -> Alcotest.fail detail
;;

let forgotten_with_its_store () =
  F.with_fixture_eio (fun t ->
    let base_path = t.base_path in
    (match Files.forget (survey t ~base_path) ~with_store:true with
     | Error Files.Log_is_there -> ()
     | Ok () | Error (Files.Not_forgotten _) -> Alcotest.fail "a workspace with a log was forgotten");
    let (_ : Z.t) = start t ~base_path in
    Sys.remove t.log_path;
    check_stays_down t ~base_path;
    forget t ~base_path ~with_store:true;
    Alcotest.(check bool) "the store is gone" false (Sys.file_exists t.store_path))
;;

(* The folder comes back out of the trash after the place was forgotten. The
   store that stayed shows that this is the newest log. *)
let forgotten_and_found_again () =
  F.with_fixture_eio (fun t ->
    let base_path = t.base_path
    and trash = Filename.concat t.root "trash.jsonl" in
    Sys.remove t.store_path;
    let found = disagreement t ~base_path in
    let (_ : string) = recover ~accepted:(head_of found) found in
    Unix.rename t.log_path trash;
    forget t ~base_path ~with_store:false;
    Unix.rename trash t.log_path;
    let (_ : string) = recover (disagreement t ~base_path) in
    Alcotest.(check bool)
      "the Admin is still signed in"
      true
      (signed_in t (start t ~base_path) t.admin_session))
;;

(* An owner who moved a folder by hand wrote an install record for the new path
   that names the same store. The workspace there needs it, so the old path is
   forgotten without it. *)
let store_of_another_path_stays () =
  F.with_fixture_eio (fun t ->
    let old_path = t.base_path
    and moved = Filename.concat t.root "moved" in
    Unix.rename old_path moved;
    record_store t ~base_path:moved t.store_path;
    Unix.mkdir old_path 0o700;
    (match Files.forget (survey t ~base_path:old_path) ~with_store:true with
     | Error (Files.Not_forgotten (_ : string)) -> ()
     | Ok () | Error Files.Log_is_there -> Alcotest.fail "the store of another path was removed");
    forget t ~base_path:old_path ~with_store:false;
    Alcotest.(check bool)
      "the Admin is still signed in at the new path"
      true
      (signed_in t (start t ~base_path:moved) t.admin_session))
;;

let () =
  let case name run = Alcotest.test_case name `Quick run in
  Alcotest.run
    "authz_recovery"
    [ ( "a store shows that the log is the newest"
      , [ case "the workspace moved" moved_workspace
        ; case "an older store does not vouch" older_store_does_not_vouch
        ; case "an open intent shows a longer log" open_intent_shows_a_longer_log
        ; case "a store that does not read" unread_store_is_not_passed_over
        ] )
    ; ( "a person says it"
      , [ case "the store is lost" lost_store
        ; case "a backup came back" restored_backup
        ; case "a time as an Admin was lost" lost_time_as_an_admin
        ; case "a permission set was lost" lost_attachment
        ; case "blocks that ended" blocks_that_ended_before_the_store_was_lost
        ] )
    ; ( "no store helps"
      , [ case "the log is broken" broken_log
        ; case "a store inside the workspace" store_inside_the_workspace
        ] )
    ; ( "the log is gone"
      , [ case "forgotten with its store" forgotten_with_its_store
        ; case "forgotten and found again" forgotten_and_found_again
        ; case "the store of another path stays" store_of_another_path_stays
        ] )
    ]
;;
