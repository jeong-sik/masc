(* The host-local activation on real files in a fresh temporary directory: it
   writes only where config.json asks for Multi_account and nothing was set up,
   and then the log holds the bootstrap and one open Admin invitation whose
   digest is that of the token it returns. The config directory is an argument,
   so no case reads or writes the install record of the operator. *)

module A = Authz_activation
module E = Authz_invite_event
module L = Authz_log
module Z = Authz_zone

let at_ms = 1_700_000_000_000
let now_ms () = at_ms

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    -> Sys.remove path
;;

type dirs =
  { base : string  (** The base path. It exists. *)
  ; config : string  (** The [masc] config directory. It does not exist. *)
  ; store : string  (** Where the activation puts the store. *)
  }

(* The zones are [Eio.Mutex]es, so every case runs in an event loop.
   Directories are 0700, which the owner check of the install record needs. *)
let with_dirs f =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "authz-activation-" "" in
    Fun.protect
      ~finally:(fun () -> remove_tree root)
      (fun () ->
        let base = Filename.concat root "base" in
        Unix.mkdir base 0o700;
        f
          { base
          ; config = Filename.concat root "config"
          ; store = Filename.concat (Filename.concat root "store") "external.jsonl"
          }))
;;

let write_file path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text);
  Unix.chmod path 0o600
;;

let ask_for_multi_account dirs =
  write_file
    (Auth.auth_config_file dirs.base)
    {|{}|}
;;

let activate ?(anonymous_mutations = false) dirs =
  A.activate
    ~base_path:dirs.base
    ~config_dir:(Some dirs.config)
    ~external_store:dirs.store
    ~anonymous_mutations
    ~now_ms
;;

let error_name : A.error -> string = function
  | A.Already_active -> "Already_active"
  | A.Turned_off -> "Turned_off"
  | A.Boot_stops _ -> "Boot_stops"
  | A.Workspace_id_not_built _ -> "Workspace_id_not_built"
  | A.Bootstrap_failed _ -> "Bootstrap_failed"
  | A.Invitation_not_written _ -> "Invitation_not_written"
;;

let activated_exn dirs =
  match activate dirs with
  | Ok activated -> activated
  | Error error -> Alcotest.failf "the activation was refused: %s" (A.error_to_string error)
;;

let check_refused label expected result =
  match result with
  | Ok (_ : A.activated) -> Alcotest.failf "%s: the activation went through" label
  | Error error -> Alcotest.(check string) label expected (error_name error)
;;

let log_path dirs = L.path_of_base_path ~base_path:dirs.base
let read_file path = In_channel.with_open_bin path In_channel.input_all
let count_lines text = List.length (String.split_on_char '\n' text) - 1

let contains ~sub text =
  let sub_length = String.length sub in
  let rec at index =
    index + sub_length <= String.length text
    && (String.equal (String.sub text index sub_length) sub || at (index + 1))
  in
  at 0
;;

let is_lowercase_hex text =
  String.for_all
    (function
      | '0' .. '9' | 'a' .. 'f' -> true
      | _ -> false)
    text
;;

(* The link with an empty base is the path, [#], and the token. *)
let token_of invitation =
  let prefix = A.invitation_path ^ "#" in
  let link = A.link ~base_url:"" invitation in
  if not (String.starts_with ~prefix link)
  then Alcotest.failf "the link %s does not start with %s" link prefix;
  String.sub link (String.length prefix) (String.length link - String.length prefix)
;;

(* ---- an activation ---- *)

let an_activation_writes_the_bootstrap_and_one_admin_invitation () =
  with_dirs (fun dirs ->
    ask_for_multi_account dirs;
    let { A.workspace_id; invitation } = activated_exn dirs in
    let token = token_of invitation in
    Alcotest.(check string)
      "the link"
      ("https://masc.example/accounts/invite#" ^ token)
      (A.link ~base_url:"https://masc.example" invitation);
    Alcotest.(check int) "the token is 32 bytes in hex" 64 (String.length token);
    Alcotest.(check bool) "the token is lowercase hex" true (is_lowercase_hex token);
    Alcotest.(check int)
      "the invitation expires a day after the clock"
      (at_ms + (24 * 60 * 60 * 1000))
      (A.expires_at_ms invitation);
    Alcotest.(check int) "two records" 2 (count_lines (read_file (log_path dirs)));
    Alcotest.(check bool)
      "the token is not on disk"
      false
      (contains ~sub:token (read_file (log_path dirs) ^ read_file dirs.store));
    match Z.open_at_start ~changes:None ~now_ms ~log_path:(log_path dirs) ~store_path:dirs.store with
    | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
    | Ok zone ->
      let state = (Z.snapshot zone).Z.state in
      (match state.Authz_state.mode with
       | Authz_mode_state.Multi_account id ->
         Alcotest.(check bool)
           "the workspace of the activation"
           true
           (Authz_types.Workspace_id.equal id workspace_id)
       | Authz_mode_state.Off _ | Authz_mode_state.Not_bootstrapped ->
         Alcotest.fail "the log does not hold Multi_account");
      (match Authz_invite_state.find state.Authz_state.invites (A.invite_id invitation) with
       | None -> Alcotest.fail "the invitation is not in the state"
       | Some found ->
         Alcotest.(check bool)
           "the digest of the token"
           true
           (E.Token_digest.equal found.Authz_invite_state.token_digest (E.Token_digest.of_token token));
         Alcotest.(check int)
           "the expiry"
           (A.expires_at_ms invitation)
           found.Authz_invite_state.expires_at_ms;
         Alcotest.(check bool)
           "an Admin invitation"
           true
           (match found.Authz_invite_state.role with
            | E.Admin -> true
            | E.Member | E.Player -> false);
         Alcotest.(check bool)
           "open"
           true
           (match found.Authz_invite_state.status with
            | Authz_invite_state.Open -> true
            | Authz_invite_state.Revoked | Authz_invite_state.Consumed _ -> false)))
;;

(* ---- refusals ---- *)

let activation_succeeds_without_config_json_and_refuses_corrupt_config () =
  with_dirs (fun dirs ->
    write_file (Auth.auth_config_file dirs.base) "{";
    check_refused "a config.json that does not decode" "Boot_stops" (activate dirs);
    Alcotest.(check bool) "no log" false (Sys.file_exists (log_path dirs));
    Alcotest.(check bool) "no store" false (Sys.file_exists dirs.store);
    Sys.remove (Auth.auth_config_file dirs.base);
    let (_ : A.activated) = activated_exn dirs in
    Alcotest.(check bool) "log written without config.json" true (Sys.file_exists (log_path dirs)))
;;

(* Design 5.1 refuses Multi_account with anonymous mutations, and an activation
   would leave an installation that does not boot. *)
let a_boot_that_would_stop_writes_nothing () =
  with_dirs (fun dirs ->
    ask_for_multi_account dirs;
    check_refused "anonymous mutations" "Boot_stops" (activate ~anonymous_mutations:true dirs);
    Alcotest.(check bool) "no log" false (Sys.file_exists (log_path dirs));
    Alcotest.(check bool) "no store" false (Sys.file_exists dirs.store))
;;

let a_second_activation_is_refused () =
  with_dirs (fun dirs ->
    ask_for_multi_account dirs;
    let (_ : A.activated) = activated_exn dirs in
    let log = read_file (log_path dirs) in
    let store = read_file dirs.store in
    check_refused "the second activation" "Already_active" (activate dirs);
    Alcotest.(check string) "the log is as it was" log (read_file (log_path dirs));
    Alcotest.(check string) "the store is as it was" store (read_file dirs.store))
;;

(* ---- one more invitation ---- *)

let invite dirs =
  A.invite ~base_path:dirs.base ~config_dir:(Some dirs.config) ~anonymous_mutations:false ~now_ms
;;

let invite_error_name : A.invite_error -> string = function
  | A.Not_activated -> "Not_activated"
  | A.Accounts_turned_off -> "Accounts_turned_off"
  | A.Not_served_as_active _ -> "Not_served_as_active"
  | A.Store_not_located _ -> "Store_not_located"
  | A.Invite_not_written _ -> "Invite_not_written"
;;

let check_invite_refused label expected result =
  match result with
  | Ok (_ : A.invitation) -> Alcotest.failf "%s: the invitation was written" label
  | Error error -> Alcotest.(check string) label expected (invite_error_name error)
;;

let an_invite_adds_one_open_admin_invitation () =
  with_dirs (fun dirs ->
    ask_for_multi_account dirs;
    let { A.invitation = first; workspace_id = _ } = activated_exn dirs in
    match invite dirs with
    | Error error -> Alcotest.failf "the invite was refused: %s" (A.invite_error_to_string error)
    | Ok second ->
      Alcotest.(check int) "three records" 3 (count_lines (read_file (log_path dirs)));
      Alcotest.(check bool)
        "another invite id"
        false
        (Authz_types.Invite_id.equal (A.invite_id first) (A.invite_id second));
      Alcotest.(check bool)
        "another token"
        false
        (String.equal (token_of first) (token_of second));
      (match Z.open_at_start ~changes:None ~now_ms ~log_path:(log_path dirs) ~store_path:dirs.store with
       | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
       | Ok zone ->
         let invites = (Z.snapshot zone).Z.state.Authz_state.invites in
         List.iter
           (fun (label, (invitation : A.invitation)) ->
             match Authz_invite_state.find invites (A.invite_id invitation) with
             | Some { Authz_invite_state.status = Authz_invite_state.Open; role = E.Admin; token_digest; _ } ->
               Alcotest.(check bool)
                 (label ^ ": the digest of its token")
                 true
                 (E.Token_digest.equal token_digest (E.Token_digest.of_token (token_of invitation)))
             | Some _ | None -> Alcotest.failf "%s is not an open Admin invitation" label)
           [ "the first invitation", first; "the second invitation", second ]))
;;

let an_invite_needs_an_active_installation () =
  with_dirs (fun dirs ->
    check_invite_refused "no config.json" "Not_activated" (invite dirs);
    ask_for_multi_account dirs;
    check_invite_refused "before the activation" "Not_activated" (invite dirs);
    Alcotest.(check bool) "no log" false (Sys.file_exists (log_path dirs));
    Alcotest.(check bool) "no store" false (Sys.file_exists dirs.store);
    let (_ : A.activated) = activated_exn dirs in
    let log = read_file (log_path dirs) in
    Sys.remove dirs.store;
    check_invite_refused "a store that is gone" "Not_served_as_active" (invite dirs);
    Alcotest.(check string) "the log is as it was" log (read_file (log_path dirs));
    Alcotest.(check bool) "no store is made" false (Sys.file_exists dirs.store))
;;

(* Simulate a historical Off mode event written by an older release. *)
let commit_historical_off dirs workspace_id =
  match Z.open_at_start ~changes:None ~now_ms:(fun () -> at_ms + 1) ~log_path:(log_path dirs) ~store_path:dirs.store with
  | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
  | Ok zone ->
    let body =
      match
        Authz_mode_event.to_body
          { Authz_mode_event.event = Authz_mode_event.Off; workspace_id }
      with
      | Ok body -> body
      | Error err -> Alcotest.failf "off body: %s" (Authz_body.error_to_string err)
    in
    (match
       Z.commit
         zone
         { Z.author = Authz_records.Author.Local_operator
         ; kind = Authz_record.Kind.Mode_event
         ; body
         }
     with
     | Ok (_ : Z.committed) -> ()
     | Error err -> Alcotest.failf "Off commit failed: %s" (Z.error_detail err))
;;

(* After a historical Off record, neither activation nor invitation writes anything. *)
let nothing_is_written_after_off () =
  with_dirs (fun dirs ->
    ask_for_multi_account dirs;
    let { A.workspace_id; invitation = _ } = activated_exn dirs in
    commit_historical_off dirs workspace_id;
    let log = read_file (log_path dirs) in
    let store = read_file dirs.store in
    check_refused "an activation" "Turned_off" (activate dirs);
    check_invite_refused "an invitation" "Accounts_turned_off" (invite dirs);
    Alcotest.(check string) "the log is as it was" log (read_file (log_path dirs));
    Alcotest.(check string) "the store is as it was" store (read_file dirs.store))
;;

let engine_name_exn name =
  match Authz_types.Engine_name.of_string name with
  | Ok value -> value
  | Error err -> Alcotest.failf "bad engine name %S: %s" name (Authz_id.error_to_string err)
;;

let auto_error_name : A.auto_bootstrap_error -> string = function
  | A.Auto_already_active -> "Auto_already_active"
  | A.Auto_turned_off -> "Auto_turned_off"
  | A.Auto_refused _ -> "Auto_refused"
  | A.Auto_default_store_invalid _ -> "Auto_default_store_invalid"
  | A.Auto_workspace_id_not_built _ -> "Auto_workspace_id_not_built"
  | A.Auto_bootstrap_failed (Authz_bootstrap.External_store_path_invalid { problem = Authz_bootstrap.Inside_base_path; _ }) ->
    "Inside_base_path"
  | A.Auto_bootstrap_failed _ -> "Auto_bootstrap_failed"
  | A.Auto_bootstrap_partial { step; _ } ->
    "Auto_bootstrap_partial:" ^ A.auto_bootstrap_step_to_string step
;;

let check_auto_refused label expected result =
  match result with
  | Ok (_ : A.auto_bootstrapped) -> Alcotest.failf "%s: auto_bootstrap succeeded" label
  | Error error -> Alcotest.(check string) label expected (auto_error_name error)
;;

let auto_bootstrap_bootstraps_fresh_workspace_with_local_operator () =
  with_dirs (fun dirs ->
    let keepers = [ engine_name_exn "haneul"; engine_name_exn "ani"; engine_name_exn "haneul" ] in
    match
      A.auto_bootstrap
        ~base_path:dirs.base
        ~config_dir:(Some dirs.config)
        ~external_store:None
        ~operator_keepers:keepers
        ~anonymous_mutations:false
        ~now_ms
    with
    | Error error ->
      Alcotest.failf "auto_bootstrap refused: %s" (A.auto_bootstrap_error_to_string error)
    | Ok result ->
      Alcotest.(check (list string))
        "deduplicated operator keepers enrolled"
        [ "ani"; "haneul" ]
        (List.map Authz_types.Engine_name.to_string result.A.operator_keepers);
      let key_perm = (Unix.stat result.A.key_path).Unix.st_perm land 0o777 in
      let sess_perm = (Unix.stat result.A.session_path).Unix.st_perm land 0o777 in
      Alcotest.(check int) "key file is 0600" 0o600 key_perm;
      Alcotest.(check int) "session file is 0600" 0o600 sess_perm;
      let key = String.trim (read_file result.A.key_path) in
      Alcotest.(check bool) "key is 64 lowercase hex" true (Authz_local_operator.is_valid_key key);
      (match Authz_local_operator.verify_key ~base_path:dirs.base key with
       | Ok () -> ()
       | Error err -> Alcotest.failf "key did not verify: %s" (Authz_local_operator.verify_error_to_string err));
      Alcotest.(check bool)
        "key secret is not written to authz log"
        false
        (contains ~sub:key (read_file (log_path dirs)));
      let cookie =
        match Authz_local_operator.read_session ~base_path:dirs.base with
        | Ok cookie -> cookie
        | Error err ->
          Alcotest.failf "session file unreadable: %s" (Authz_local_operator.session_read_error_to_string err)
      in
      (match Z.open_at_start ~changes:None ~now_ms ~log_path:(log_path dirs) ~store_path:result.A.external_store with
       | Error err -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string err)
       | Ok zone ->
         (match Z.read zone with
          | Error err -> Alcotest.failf "zone uncertain: %s" (Z.uncertain_to_string err)
          | Ok trusted ->
            let state = (trusted :> Z.snapshot).Z.state in
            Alcotest.(check bool)
              "Local_operator is active Admin"
              true
              (Authz_principal_state.is_admin state.Authz_state.principals result.A.user_id);
            Alcotest.(check (option string))
              "Local_operator identity bound"
              (Some (Authz_types.User_id.to_string result.A.user_id))
              (Option.map
                 Authz_types.User_id.to_string
                 (Authz_principal_state.find_identity
                    state.Authz_state.principals
                    Authz_external_identity.local_operator));
            Alcotest.(check bool)
              "operator keepers registered"
              true
              (Authz_keeper_state.engine_owner state.Authz_state.keepers "haneul"
               = Some Authz_keeper_state.Operator
               && Authz_keeper_state.engine_owner state.Authz_state.keepers "ani"
                  = Some Authz_keeper_state.Operator);
            (match Authz_browser_session.authenticate trusted ~now_ms:at_ms cookie with
             | Ok { Authz_browser_session.user_id; _ } ->
               Alcotest.(check bool)
                 "session belongs to Local_operator"
                 true
                 (Authz_types.User_id.equal user_id result.A.user_id)
             | Error refusal ->
               Alcotest.failf
                 "session refused: %s"
                 (Authz_browser_session.refusal_to_string refusal))));
      check_auto_refused
        "second auto_bootstrap is refused as already active"
        "Auto_already_active"
        (A.auto_bootstrap
           ~base_path:dirs.base
           ~config_dir:(Some dirs.config)
           ~external_store:None
           ~operator_keepers:[]
           ~anonymous_mutations:false
           ~now_ms))
;;

let must show = function
  | Ok value -> value
  | Error error -> Alcotest.fail (show error)
;;

let current_installation dirs =
  match
    Authz_boot_mode_read.boot
      ~base_path:dirs.base
      ~config_dir:(Some dirs.config)
      ~anonymous_mutations:false
  with
  | Ok (Authz_boot_mode_read.Multi_account booted) -> booted
  | Ok (Needs_auto_bootstrap _) | Error _ ->
    Alcotest.fail "expected the committed installation"
;;

let credential_write_retry () =
  with_dirs (fun dirs ->
    let local_key = Authz_local_operator.key_path ~base_path:dirs.base in
    Fs_compat.mkdir_p (Filename.dirname local_key);
    Unix.chmod (Filename.dirname local_key) 0o700;
    Unix.mkdir local_key 0o700;
    let start () =
      A.auto_bootstrap
        ~base_path:dirs.base
        ~config_dir:(Some dirs.config)
        ~external_store:None
        ~operator_keepers:[]
        ~anonymous_mutations:false
        ~now_ms
    in
    check_auto_refused
      "credential write is refused"
      "Auto_bootstrap_partial:write_local_operator_key"
      (start ());
    Unix.rmdir local_key;
    let result = must A.auto_bootstrap_error_to_string (start ()) in
    Alcotest.(check bool)
      "ordinary retry creates the initial credential"
      true
      (Sys.file_exists result.session_path))
;;

let with_pending_initial_invite dirs f =
  let base_path = dirs.base in
  let lifetime = 86_400_000 in
  let module Plan = Authz_initial_operator in
  let p, key, cookie =
    must
      Fun.id
      (Plan.create ~expires:(at_ms + lifetime) ~keepers:[ engine_name_exn "ani" ])
  in
  let workspace_id = must Fun.id (Plan.workspace_id p) in
  let local = must Authz_local_operator.write_error_to_string in
  ignore (local (Authz_local_operator.write_key ~base_path key) : string);
  ignore (local (Authz_local_operator.write_session ~base_path cookie) : string);
  must
    Authz_local_operator.write_error_to_string
    (Authz_local_operator.write_initial_setup ~base_path (Plan.encode p));
  ignore
    (must
       Authz_bootstrap.error_to_string
       (Authz_bootstrap.fresh_bootstrap
          { base_path
          ; config_dir = Some dirs.config
          ; external_store = dirs.store
          ; workspace_id
          ; now_ms
          })
     : Authz_bootstrap.completed);
  let open_zone now_ms =
    must
      Z.open_error_to_string
      (Z.open_at_start ~changes:None ~now_ms ~log_path:(log_path dirs) ~store_path:dirs.store)
  in
  let records = must Fun.id (Plan.records p) in
  let initial = List.nth records 1 in
  ignore (must Z.error_detail (Z.commit (open_zone now_ms) initial) : Z.committed);
  f ~base_path ~lifetime ~plan:p ~cookie ~open_zone ~initial
;;

let revoked_or_missing_initial_credential () =
  with_dirs (fun dirs ->
    with_pending_initial_invite
      dirs
      (fun ~base_path ~lifetime:_ ~plan:_ ~cookie:_ ~open_zone ~initial ->
         let booted = current_installation dirs in
         let key_path = Authz_local_operator.key_path ~base_path in
         let key = String.trim (read_file key_path) in
         Sys.remove key_path;
         let before = read_file (log_path dirs) in
         Alcotest.(check bool)
           "no recovery from a missing key"
           true
           (Result.is_error (A.resume_initial_operator ~booted ~now_ms));
         Alcotest.(check string) "no grant appended" before (read_file (log_path dirs));
         ignore
           (must
              Authz_local_operator.write_error_to_string
              (Authz_local_operator.write_key ~base_path key)
            : string);
         let invite =
           must
             Authz_invite_event.error_to_string
             (Authz_invite_event.of_body initial.Z.body)
         in
         let body =
           must
             Authz_body.error_to_string
             (Authz_invite_event.to_body
                (Revoked { invite_id = Authz_invite_event.invite_id invite }))
         in
         ignore
           (must
              Z.error_detail
              (Z.commit
                 (open_zone now_ms)
                 { author = Local_operator; kind = Invite; body })
            : Z.committed);
         let before = read_file (log_path dirs) in
         Alcotest.(check bool)
           "no recovery from a revoked enrollment"
           true
           (Result.is_error (A.resume_initial_operator ~booted ~now_ms));
         Alcotest.(check string)
           "no replacement after revocation"
           before
           (read_file (log_path dirs))))
;;

let resume_initial_admission () =
  with_dirs (fun dirs ->
    with_pending_initial_invite
      dirs
      (fun ~base_path ~lifetime ~plan:p ~cookie ~open_zone ~initial:_ ->
         let module Plan = Authz_initial_operator in
         let later () = at_ms + (2 * lifetime) in
         let booted = current_installation dirs in
         must Fun.id (A.resume_initial_operator ~booted ~now_ms:later);
         let zone = open_zone later in
         let snapshot = must (fun _ -> "zone uncertain") (Z.read zone) in
         let auth =
           must
             Authz_browser_session.refusal_to_string
             (Authz_browser_session.authenticate snapshot ~now_ms:(later ()) cookie)
         in
         Alcotest.(check bool)
           "original credential acts as the planned operator"
           true
           (Authz_types.User_id.equal (Plan.user_id p) auth.user_id);
         Alcotest.(check bool)
           "the existing principal has the admin role"
           true
           (Authz_principal_state.is_admin
              (snapshot :> Z.snapshot).state.principals
              (Plan.user_id p));
         Alcotest.(check bool)
           "operator keeper is registered"
           true
           (Authz_keeper_state.engine_owner (snapshot :> Z.snapshot).state.keepers "ani"
            = Some Authz_keeper_state.Operator);
         let original_key = read_file (Authz_local_operator.key_path ~base_path) in
         must
           Authz_browser_session.error_to_string
           (Authz_browser_session.sign_out
              zone
              ~user_id:(Plan.user_id p)
              (Authz_browser_session.Cookie.session_id cookie));
         let revoked_log = read_file (log_path dirs) in
         must
           Authz_local_operator.write_error_to_string
           (Authz_local_operator.write_initial_setup ~base_path (Plan.encode p));
         must Fun.id (A.resume_initial_operator ~booted ~now_ms:later);
         Alcotest.(check string)
           "a stale plan preserves signout"
           revoked_log
           (read_file (log_path dirs));
         Alcotest.(check string)
           "operator key did not rotate"
           original_key
           (read_file (Authz_local_operator.key_path ~base_path))))
;;

let manual_activation_does_not_adopt_initial_plan () =
  with_dirs (fun dirs ->
    ask_for_multi_account dirs;
    ignore (activated_exn dirs : A.activated);
    let prior = read_file (log_path dirs) in
    let p, _, _ =
      must Fun.id (Authz_initial_operator.create ~expires:(at_ms + 86400000) ~keepers:[])
    in
    must
      Authz_local_operator.write_error_to_string
      (Authz_local_operator.write_initial_setup
         ~base_path:dirs.base
         (Authz_initial_operator.encode p));
    Alcotest.(check bool)
      "manual activation cannot adopt unrelated plan"
      true
      (Result.is_error
         (A.resume_initial_operator ~booted:(current_installation dirs) ~now_ms));
    Alcotest.(check string) "manual history unchanged" prior (read_file (log_path dirs)))
;;

let auto_bootstrap_fails_closed_when_store_inside_base_path_or_not_fresh () =
  with_dirs (fun dirs ->
    let nested_config = Filename.concat dirs.base ".config/masc" in
    check_auto_refused
      "base_path containing config_dir (e.g. $HOME) fails closed"
      "Inside_base_path"
      (A.auto_bootstrap
         ~base_path:dirs.base
         ~config_dir:(Some nested_config)
         ~external_store:None
         ~operator_keepers:[]
         ~anonymous_mutations:false
         ~now_ms);
    Alcotest.(check bool) "no log written" false (Sys.file_exists (log_path dirs));
    check_auto_refused
      "anonymous_mutations refused"
      "Auto_refused"
      (A.auto_bootstrap
         ~base_path:dirs.base
         ~config_dir:(Some dirs.config)
         ~external_store:None
         ~operator_keepers:[]
         ~anonymous_mutations:true
         ~now_ms);
    (* After activation + log deletion, store still holds history -> Rewound_before_bootstrap *)
    ask_for_multi_account dirs;
    let (_ : A.activated) = activated_exn dirs in
    Sys.remove (log_path dirs);
    check_auto_refused
      "missing log with populated external store fails closed"
      "Auto_refused"
      (A.auto_bootstrap
         ~base_path:dirs.base
         ~config_dir:(Some dirs.config)
         ~external_store:None
         ~operator_keepers:[]
         ~anonymous_mutations:false
         ~now_ms);
    (* P1 symlink check: a symlink at <base_path>/.masc/auth pointing to a same-UID
       directory must be rejected by both write_key and verify_key. *)
    let alt_base = Filename.concat (Filename.dirname dirs.base) "alt-symlink-base" in
    let alt_target = Filename.concat (Filename.dirname dirs.base) "alt-symlink-target" in
    Unix.mkdir alt_base 0o700;
    Unix.mkdir alt_target 0o700;
    Unix.mkdir (Filename.concat alt_base ".masc") 0o700;
    Unix.symlink alt_target (Filename.concat (Filename.concat alt_base ".masc") "auth");
    let candidate_key = Authz_local_operator.draw_key () in
    (match Authz_local_operator.write_key ~base_path:alt_base candidate_key with
     | Error (Authz_local_operator.Directory_unusable _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "write_key followed a symlink at .masc/auth");
    (match Authz_local_operator.verify_key ~base_path:alt_base candidate_key with
     | Error (Authz_local_operator.Key_unreadable _) -> ()
     | Ok () | Error _ -> Alcotest.fail "verify_key followed a symlink at .masc/auth"))
;;

let local_operator_pat_persistence_and_mcp_scope_config () =
  with_dirs (fun dirs ->
    (match Authz_local_operator.read_pat ~base_path:dirs.base with
     | Error Authz_local_operator.Pat_absent -> ()
     | Ok _ | Error (Authz_local_operator.Pat_unreadable _ | Authz_local_operator.Pat_malformed) ->
       Alcotest.fail "fresh workspace must report Pat_absent");
    match
      A.auto_bootstrap
        ~base_path:dirs.base
        ~config_dir:(Some dirs.config)
        ~external_store:None
        ~operator_keepers:[]
        ~anonymous_mutations:false
        ~now_ms
    with
    | Error error ->
      Alcotest.failf "auto_bootstrap refused: %s" (A.auto_bootstrap_error_to_string error)
    | Ok result ->
      (match Z.open_at_start ~changes:None ~now_ms ~log_path:(log_path dirs) ~store_path:result.A.external_store with
       | Error err -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string err)
       | Ok zone ->
         let pat =
           match
             Authz_pat.issue
               zone
               ~user_id:result.A.user_id
               ~draw:(fun () -> "0123456789abcdef0123456789abcdef")
               ~scope:Authz_local_operator.mcp_pat_scope
               ~expires_at_ms:None
           with
           | Ok pat -> pat
           | Error err -> Alcotest.failf "mcp_pat_scope issue failed: %s" (Authz_pat.error_to_string err)
         in
         let raw_pat = Authz_credential_token.Pat.to_string pat in
         Alcotest.(check bool) "issued PAT uses mpat_ prefix" true (String.starts_with ~prefix:"mpat_" raw_pat);
         (* RFC keeper-events-reach-their-readers D7: the operator's MCP
            clients reach Operator Keepers through this effect, named in
            the scope because [All] would not count. *)
         List.iter
           (fun effect_ ->
             Alcotest.(check bool)
               ("mcp_pat_scope names " ^ Authz_types.Effect.to_string effect_)
               true
               (Authz_types.Effect_scope.names
                  effect_
                  Authz_local_operator.mcp_pat_scope.Authz_types.Authorization_scope.allowed_effects))
           Authz_types.Effect.[ Manage_operator_keeper; Manage_own_keeper; Read_state ];
         let pat_file =
           match Authz_local_operator.write_pat ~base_path:dirs.base pat with
           | Ok path -> path
           | Error err -> Alcotest.failf "write_pat failed: %s" (Authz_local_operator.write_error_to_string err)
         in
         Alcotest.(check int) "pat file is 0600" 0o600 ((Unix.stat pat_file).Unix.st_perm land 0o777);
         (match Authz_local_operator.read_pat ~base_path:dirs.base with
          | Ok loaded ->
            Alcotest.(check string)
              "read_pat round-trips token"
              raw_pat
              (Authz_credential_token.Pat.to_string loaded)
          | Error err ->
            Alcotest.failf "read_pat failed: %s" (Authz_local_operator.pat_read_error_to_string err));
         let check_issue_body expires_at_ms =
           let body_str = Authz_local_operator.mcp_pat_issue_body ~expires_at_ms in
           match Authz_body.of_yojson (Yojson.Safe.from_string body_str) with
           | Ok (Authz_body.Object [ ("scope", scope_body); ("expires_at_ms", expiry_body) ]) ->
             (match Authz_scope_body.of_body scope_body with
              | Ok decoded ->
                Alcotest.(check bool)
                  "mcp_pat_issue_body round-trips mcp_pat_scope"
                  true
                  (Authz_types.Authorization_scope.equal decoded Authz_local_operator.mcp_pat_scope)
              | Error err ->
                Alcotest.failf "mcp_pat_issue_body scope invalid: %s" (Authz_scope_body.error_to_string err));
             (match expires_at_ms, expiry_body with
              | None, Authz_body.Null -> ()
              | Some expected, Authz_body.Int actual ->
                Alcotest.(check int) "expires_at_ms matches" expected actual
              | (None | Some _), _ -> Alcotest.fail "unexpected expires_at_ms encoding")
           | Ok _ | Error _ -> Alcotest.failf "mcp_pat_issue_body malformed: %s" body_str
         in
         check_issue_body None;
         check_issue_body (Some (at_ms + 3_600_000));
         let trusted =
           match Z.read zone with
           | Ok trusted -> trusted
           | Error err -> Alcotest.failf "zone uncertain: %s" (Z.uncertain_to_string err)
         in
         let gate_req =
           { Masc.Auth_gate.credentials =
               { Authz_credential_presentation.authorization = [ "Bearer " ^ raw_pat ]
               ; internal_token = []
               ; session_cookies = []
               ; query_credential = false
               }
           ; method_ = Authz_browser_request.Safe
           ; origin = Authz_browser_request.No_origin
           ; csrf = None
           }
         in
         let check_allowed label access =
           match Masc.Auth_gate.decide trusted ~now_ms:at_ms access gate_req with
           | Ok (Masc.Auth_gate.Authenticated _) -> ()
           | Ok (Masc.Auth_gate.Anonymous | Masc.Auth_gate.Judged_by_route) ->
             Alcotest.failf "%s: expected Authenticated" label
           | Error reason ->
             Alcotest.failf "%s: refused (%s)" label (Masc.Auth_gate.reason_to_string reason)
         in
         check_allowed "Read_auth" Masc.Route_access.Read_auth;
         check_allowed "CanReadState" (Masc.Route_access.Token_permission Masc_domain.CanReadState);
         check_allowed "CanBroadcast" (Masc.Route_access.Token_permission Masc_domain.CanBroadcast);
         check_allowed "Manage_own_keeper" Masc.Route_access.Manage_own_keeper;
         (match
            Masc.Auth_gate.decide
              trusted
              ~now_ms:at_ms
              (Masc.Route_access.Token_permission Masc_domain.CanAdmin)
              gate_req
          with
          | Error (Masc.Auth_gate.Pat_admin_permission Masc_domain.CanAdmin) -> ()
          | Ok _ | Error _ -> Alcotest.fail "MCP PAT must never satisfy CanAdmin");
         Alcotest.(check bool) "env client" true (Authz_local_operator.mcp_client_of_string "env" = Some Authz_local_operator.Env);
         Alcotest.(check bool) "codex client" true (Authz_local_operator.mcp_client_of_string "codex" = Some Authz_local_operator.Codex);
         Alcotest.(check bool) "claude-desktop client" true (Authz_local_operator.mcp_client_of_string "claude-desktop" = Some Authz_local_operator.Claude_desktop);
         Alcotest.(check bool) "unknown client" true (Authz_local_operator.mcp_client_of_string "cursor" = None);
         let dashboard_url = "http://127.0.0.1:8935/" in
         let mcp_url = "http://127.0.0.1:8935/mcp" in
         List.iter
           (fun client ->
             let rendered =
               Authz_local_operator.render_mcp_client_config
                 ~dashboard_url
                 ~mcp_url
                 ~token_env_var:"MASC_TOKEN"
                 ~token:pat
                 client
             in
             Alcotest.(check bool) "rendered block carries PAT" true (contains ~sub:raw_pat rendered);
             Alcotest.(check bool) "no ?token= query string" false (contains ~sub:"?token=" rendered);
             Alcotest.(check bool) "no ?agent= query string" false (contains ~sub:"?agent=" rendered))
           [ Authz_local_operator.Env
           ; Authz_local_operator.Codex
           ; Authz_local_operator.Claude_desktop
           ];
         let claude_block =
           Authz_local_operator.render_mcp_client_config
             ~dashboard_url
             ~mcp_url
             ~token_env_var:"MASC_TOKEN"
             ~token:pat
             Authz_local_operator.Claude_desktop
         in
         let json_body =
           match String.index_opt claude_block '\n' with
           | Some idx -> String.sub claude_block (idx + 1) (String.length claude_block - idx - 1)
           | None -> claude_block
         in
         ignore (Yojson.Safe.from_string json_body : Yojson.Safe.t);
         write_file pat_file "not-a-valid-pat\n";
         (match Authz_local_operator.read_pat ~base_path:dirs.base with
          | Error Authz_local_operator.Pat_malformed -> ()
          | Ok _ | Error (Authz_local_operator.Pat_absent | Authz_local_operator.Pat_unreadable _) ->
            Alcotest.fail "malformed PAT file must report Pat_malformed")))
;;

let () =
  Alcotest.run
    "authz_activation"
    [ ( "activation"
      , [ Alcotest.test_case
            "the bootstrap and one Admin invitation"
            `Quick
            an_activation_writes_the_bootstrap_and_one_admin_invitation
        ; Alcotest.test_case
            "auto_bootstrap provisions Local_operator, keepers, and 0600 files"
            `Quick
            auto_bootstrap_bootstraps_fresh_workspace_with_local_operator
        ; Alcotest.test_case
            "local-operator PAT persistence, scope gate, and MCP config rendering"
            `Quick
            local_operator_pat_persistence_and_mcp_scope_config
        ; Alcotest.test_case "retry a failed first credential write" `Quick credential_write_retry
        ; Alcotest.test_case "resume the enrolled operator after the initial invite deadline" `Quick resume_initial_admission
        ; Alcotest.test_case "missing credential or revoked enrollment cannot grant" `Quick revoked_or_missing_initial_credential
        ; Alcotest.test_case "manual activation cannot adopt an initial plan" `Quick manual_activation_does_not_adopt_initial_plan
        ; Alcotest.test_case
            "auto_bootstrap fails closed on $HOME / non-fresh workspaces"
            `Quick
            auto_bootstrap_fails_closed_when_store_inside_base_path_or_not_fresh
        ] )
    ; ( "refusals"
      , [ Alcotest.test_case
            "corrupt config refused, missing config allowed"
            `Quick
            activation_succeeds_without_config_json_and_refuses_corrupt_config
        ; Alcotest.test_case
            "a boot that would stop"
            `Quick
            a_boot_that_would_stop_writes_nothing
        ; Alcotest.test_case "a second activation" `Quick a_second_activation_is_refused
        ] )
    ; ( "invite"
      , [ Alcotest.test_case
            "one more open Admin invitation"
            `Quick
            an_invite_adds_one_open_admin_invitation
        ; Alcotest.test_case
            "an active installation"
            `Quick
            an_invite_needs_an_active_installation
        ] )
    ; "after Off", [ Alcotest.test_case "nothing is written" `Quick nothing_is_written_after_off ]
    ]
;;
