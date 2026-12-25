(* What the boot reads for the account mode, on real files in a fresh temporary
   directory: config.json, the authorization log, the install record and the
   external store. Installations are made by the real Fresh_bootstrap, then
   taken back the way a restore or a lost file would. The config directory is
   an argument, so no case reads or writes the install record of the operator. *)

module B = Authz_boot_mode
module Read = Authz_boot_mode_read
module I = Authz_install_record
module L = Authz_log
module R = Authz_record

let workspace =
  match Authz_types.Workspace_id.of_string "workspace-1" with
  | Ok id -> id
  | Error _ -> Alcotest.fail "fixture id rejected by Authz_id"
;;

let at_ms = 1_700_000_000_000

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Unix.chmod path 0o700;
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    -> Sys.remove path
;;

type dirs =
  { base : string  (** The base path. It exists. *)
  ; config : string  (** The [masc] config directory. It does not exist. *)
  ; store : string  (** Where a bootstrap puts the store. *)
  }

(* The zones of the log and the store are [Eio.Mutex]es, so every case runs in
   an event loop. Directories are 0700, which the owner check of the install
   record needs. *)
let with_dirs f =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "authz-boot-mode-read-" "" in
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

let write_config dirs text = write_file (Auth.auth_config_file dirs.base) text

let bootstrap dirs =
  match
    Authz_bootstrap.fresh_bootstrap
      { Authz_bootstrap.base_path = dirs.base
      ; config_dir = Some dirs.config
      ; external_store = dirs.store
      ; workspace_id = workspace
      ; now_ms = (fun () -> at_ms)
      }
  with
  | Ok _ -> ()
  | Error error -> Alcotest.failf "bootstrap refused: %s" (Authz_bootstrap.error_to_string error)
;;

let install_record_file dirs =
  match I.locate ~config_dir:(Some dirs.config) ~base_path:dirs.base with
  | Ok (I.Located record) -> I.file_path record
  | Ok I.No_config_dir -> Alcotest.fail "the config directory is known"
  | Error error -> Alcotest.fail (I.locate_error_to_string error)
;;

let input dirs = Read.input ~base_path:dirs.base ~config_dir:(Some dirs.config)
let messages dirs = Read.messages ~base_path:dirs.base ~config_dir:(Some dirs.config)

let decision_label = function
  | Read.Boot_auto_bootstrap -> "boot auto bootstrap"
  | Read.Stop (Read.Refuse (first, rest)) ->
    "refuse: " ^ String.concat "; " (List.map B.refusal_to_string (first :: rest))
  | Read.Boot_multi_account -> "boot multi-account"
  | Read.Stop Read.Authorization_uncertain -> "authorization uncertain"
;;

let refused = function
  | Read.Stop (Read.Refuse (first, rest)) -> Some (first, rest)
  | Read.Boot_auto_bootstrap
  | Read.Boot_multi_account
  | Read.Stop Read.Authorization_uncertain -> None
;;

(* The first reason of a refusal, for the cases that care which check stopped
   the boot and not what the detail says. *)
let check_refused_by name expected dirs =
  let d = Read.decide (input dirs) in
  match refused d with
  | Some (first, _) when expected first -> ()
  | Some _ | None -> Alcotest.failf "%s: got %s" name (decision_label d)
;;

let log_unreadable = function
  | B.Authorization_log_unreadable _ -> true
  | _ -> false
;;

let store_unreadable = function
  | B.External_store_unreadable _ -> true
  | _ -> false
;;

let decision = Alcotest.testable (fun fmt d -> Format.pp_print_string fmt (decision_label d)) ( = )
let check_decision name expected dirs = Alcotest.check decision name expected (Read.decide (input dirs))

(* ---- the config directory ---- *)

(* One resolver serves the install record and the default base path record, so
   a bootstrap and a boot cannot look in two places. *)
let test_config_dir () =
  let check name expected ~xdg_config_home ~home =
    Alcotest.(check (option string))
      name
      expected
      (Env_config_core.masc_config_dir_of ~xdg_config_home ~home)
  in
  check "absolute XDG" (Some "/x/masc") ~xdg_config_home:(Some "/x") ~home:(Some "/h");
  check "XDG with spaces" (Some "/x/masc") ~xdg_config_home:(Some " /x ") ~home:(Some "/h");
  check "relative XDG falls back to HOME" (Some "/h/.config/masc") ~xdg_config_home:(Some "x") ~home:(Some "/h");
  check "empty XDG falls back to HOME" (Some "/h/.config/masc") ~xdg_config_home:(Some "") ~home:(Some "/h");
  check "nothing" None ~xdg_config_home:None ~home:None;
  check "empty HOME" None ~xdg_config_home:None ~home:(Some " ")
;;

(* ---- config.json on disk ---- *)

let config_label = function
  | B.Decoded -> "decoded"
  | B.Not_decoded _ -> "unreadable"
;;

let check_config name expected dirs =
  Alcotest.(check string) name expected (config_label (Read.read_config ~base_path:dirs.base))
;;

let test_config_file () =
  with_dirs (fun dirs ->
    check_config "missing file" "decoded" dirs;
    write_config dirs {|{}|};
    check_config "no login client" "decoded" dirs;
    write_config dirs {|{"enabled":true,"account_m|};
    check_config "cut file" "unreadable" dirs;
    write_config dirs {|[1]|};
    check_config "top-level array" "unreadable" dirs;
    (* The keys the account settings had before are unknown fields now. *)
    write_config dirs {|{"enabled":true,"require_token":true,"account_mode":"Multi_account"}|};
    check_config "the removed keys" "unreadable" dirs;
    check_refused_by "the removed keys refuse" (function B.Config_unreadable _ -> true | _ -> false) dirs)
;;

(* What a command that holds no lease reads: whether config.json decodes. *)
let test_check_config_without_the_lease () =
  with_dirs (fun dirs ->
    let check name expected =
      let shown = function
        | Ok () -> "ok"
        | Error refusal -> "refused: " ^ B.refusal_to_string refusal
      in
      Alcotest.(check string) name (shown expected) (shown (Read.check_config ~base_path:dirs.base))
    in
    check "missing file" (Ok ());
    write_config dirs {|{}|};
    check "no login client" (Ok ());
    write_config dirs {|{"account_mode":"Multi_account"}|};
    let unknown = B.Config_unreadable {|auth_config_of_yojson fields mismatch (unknown=[account_mode])|} in
    check "a removed key" (Error unknown);
    check_decision
      "and the boot refuses it with the same reason"
      (Read.Stop (Read.Refuse (unknown, [])))
      dirs;
    write_config dirs {|{"google":{"client_id":"x"},"google":{"client_id":"y"}}|};
    check
      "twice"
      (Error (B.Config_unreadable {|auth_config_of_yojson fields mismatch (repeated=[google])|})))
;;

(* ---- the table, on real installations ---- *)

let test_nothing_set_up () =
  with_dirs (fun dirs ->
    check_decision "no files -> auto bootstrap" Read.Boot_auto_bootstrap dirs;
    write_config dirs {|{"account_mode":"Single_user"}|};
    check_refused_by
      "a removed key refuses"
      (function B.Config_unreadable _ -> true | _ -> false)
      dirs;
    write_config dirs {|{}|};
    check_decision "fresh, with a config -> auto bootstrap" Read.Boot_auto_bootstrap dirs)
;;

let test_bootstrapped () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    write_config dirs {|{}|};
    check_decision "active multi-account" Read.Boot_multi_account dirs;
    (* A cut config fails closed. *)
    write_config dirs {|{"enabled":true,"acc|};
    check_refused_by
      "cut config fails closed"
      (function B.Config_unreadable _ -> true | _ -> false)
      dirs)
;;

let test_restored_before_bootstrap () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    (* A restore of the base path from before the bootstrap: no log, no
       config, and the record and the store outside the base path. *)
    Sys.remove (L.path_of_base_path ~base_path:dirs.base);
    check_decision "rewind without config" (Read.Stop (Read.Refuse (B.Rewound_before_bootstrap, []))) dirs;
    write_config dirs {|{}|};
    check_decision "rewind with Multi_account" (Read.Stop (Read.Refuse (B.Rewound_before_bootstrap, []))) dirs;
    (match Read.boot ~base_path:dirs.base ~config_dir:(Some dirs.config) with
     | Ok (Read.Needs_auto_bootstrap _ | Read.Multi_account (_ : Read.multi_account)) ->
       Alcotest.fail "a rewound base path booted"
     | Error ((_ : string), rest) ->
       Alcotest.(check bool)
         "the refusal names the store file"
         true
         (List.exists (fun line -> String_util.contains_substring line dirs.store) rest));
    (* The way out when no backup is left. *)
    Sys.remove dirs.store;
    check_decision "fresh once that file is gone" Read.Boot_auto_bootstrap dirs)
;;

(* Simulate a historical Off mode event written by an older release. *)
let turn_off dirs =
  match
    Authz_zone.open_at_start ~changes:None
      ~now_ms:(fun () -> at_ms + 1)
      ~log_path:(L.path_of_base_path ~base_path:dirs.base)
      ~store_path:dirs.store
  with
  | Error error -> Alcotest.failf "zone not opened: %s" (Authz_zone.open_error_to_string error)
  | Ok zone ->
    let body =
      match Authz_mode_event.to_body { Authz_mode_event.event = Authz_mode_event.Off; workspace_id = workspace } with
      | Ok body -> body
      | Error error -> Alcotest.failf "off body: %s" (Authz_body.error_to_string error)
    in
    (match
       Authz_zone.commit
         zone
         { Authz_zone.author = Authz_records.Author.Local_operator
         ; kind = R.Kind.Mode_event
         ; body
         }
     with
     | Ok (_ : Authz_zone.committed) -> ()
     | Error error -> Alcotest.failf "Off commit failed: %s" (Authz_zone.error_detail error))
;;

let test_turned_off () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    turn_off dirs;
    write_config dirs {|{}|};
    (* A historical Off record refuses boot whether the external store is
       intact or missing. *)
    check_decision "historical Off refuses boot" (Read.Stop (Read.Refuse (B.Accounts_turned_off, []))) dirs;
    Sys.remove dirs.store;
    check_decision "historical Off without store refuses boot" (Read.Stop (Read.Refuse (B.Accounts_turned_off, []))) dirs)
;;

let test_install_record_lost () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    write_config dirs {|{}|};
    Sys.remove (install_record_file dirs);
    (* Row 8: the log made Multi_account and the high-water mark is absent. *)
    check_decision "row 8" (Read.Stop Read.Authorization_uncertain) dirs;
    match Read.boot ~base_path:dirs.base ~config_dir:(Some dirs.config) with
    | Ok (Read.Needs_auto_bootstrap _ | Read.Multi_account (_ : Read.multi_account)) ->
      Alcotest.fail "missing install record booted"
    | Error (first, rest) ->
      Alcotest.(check bool)
        "default refusal keeps no-recovery wording when no data-volume record exists"
        true
        (String_util.contains_substring first "no recovery procedure");
      Alcotest.(check bool)
        "detail explains missing external store"
        true
        (List.exists
           (fun line -> String_util.contains_substring line "no external store answers")
           rest))
;;

(* On macOS, a workspace originally bootstrapped under [/System/Volumes/Data/...]
   is refused when booted under its short path because the install record is
   named after the long path. The refusal must not claim there is no recovery
   procedure: it names the old record file and the two update steps (base_path
   and target filename), and following those two steps lets boot succeed
   without moving the external store. *)
let test_macos_data_volume_install_record () =
  let volume = "/System/Volumes/Data" in
  if not (Sys.file_exists volume) then Alcotest.skip ();
  with_dirs (fun dirs ->
    let short_base = Unix.realpath dirs.base in
    let long_base = volume ^ short_base in
    if not (Sys.file_exists long_base) then Alcotest.skip ();
    (match
       Authz_bootstrap.fresh_bootstrap
         { Authz_bootstrap.base_path = long_base
         ; config_dir = Some dirs.config
         ; external_store = dirs.store
         ; workspace_id = workspace
         ; now_ms = (fun () -> at_ms)
         }
     with
     | Ok _ -> ()
     | Error error ->
       Alcotest.failf "long-path bootstrap refused: %s" (Authz_bootstrap.error_to_string error));
    write_config dirs {|{}|};
    let old_record_file =
      match I.locate ~config_dir:(Some dirs.config) ~base_path:long_base with
      | Ok (I.Located record) -> I.file_path record
      | Ok I.No_config_dir -> Alcotest.fail "config dir is known"
      | Error error -> Alcotest.fail (I.locate_error_to_string error)
    in
    let new_record_file = install_record_file dirs in
    Alcotest.(check bool)
      "long and short install records have distinct filenames"
      true
      (not (String.equal old_record_file new_record_file));
    check_decision "short path sees Authorization_uncertain" (Read.Stop Read.Authorization_uncertain) dirs;
    (match Read.boot ~base_path:dirs.base ~config_dir:(Some dirs.config) with
     | Ok (Read.Needs_auto_bootstrap _ | Read.Multi_account (_ : Read.multi_account)) ->
       Alcotest.fail "short path booted without updated install record"
     | Error (first, rest) ->
       Alcotest.(check bool)
         "refusal does not falsely claim no recovery procedure"
         false
         (String_util.contains_substring first "no recovery procedure");
       Alcotest.(check bool)
         "refusal keeps AuthorizationUncertain tag"
         true
         (String_util.contains_substring first "AuthorizationUncertain");
       let detail = String.concat "\n" rest in
       Alcotest.(check bool) "names old record file" true (String_util.contains_substring detail old_record_file);
       Alcotest.(check bool) "names short base_path" true (String_util.contains_substring detail short_base);
       Alcotest.(check bool) "names target record file" true (String_util.contains_substring detail new_record_file));
    (* If a short-path install record already exists (pointing to a missing store),
       do not offer the long-path migration message. *)
    let missing_store = Filename.concat (Filename.dirname dirs.store) "missing.jsonl" in
    write_file
      new_record_file
      (Yojson.Safe.to_string
         (`Assoc [ "base_path", `String short_base; "external_store", `String missing_store ])
       ^ "\n");
    (match Read.boot ~base_path:dirs.base ~config_dir:(Some dirs.config) with
     | Ok (Read.Needs_auto_bootstrap _ | Read.Multi_account (_ : Read.multi_account)) ->
       Alcotest.fail "missing store booted"
     | Error (first, _rest) ->
       Alcotest.(check bool)
         "existing short record falls back to default message"
         true
         (String_util.contains_substring first "no recovery procedure"));
    Sys.remove new_record_file;
    (* Perform the exact two-step recovery: rewrite base_path to short_base,
       keep external_store unchanged, and rename old_record_file to new_record_file. *)
    let old_text = In_channel.with_open_bin old_record_file In_channel.input_all in
    let store_from_old =
      match Yojson.Safe.from_string old_text with
      | `Assoc fields ->
        (match List.assoc_opt "external_store" fields with
         | Some (`String store) -> store
         | Some _ | None -> Alcotest.fail "old install record missing external_store")
      | _ -> Alcotest.fail "old install record is not a JSON object"
    in
    write_file
      new_record_file
      (Yojson.Safe.to_string
         (`Assoc [ "base_path", `String short_base; "external_store", `String store_from_old ])
       ^ "\n");
    Sys.remove old_record_file;
    match Read.boot ~base_path:dirs.base ~config_dir:(Some dirs.config) with
    | Error (first, rest) ->
      Alcotest.failf
        "boot still refused after two-step recovery: %s"
        (String.concat "; " (first :: rest))
    | Ok (Read.Needs_auto_bootstrap _) ->
      Alcotest.fail "boot asked for auto bootstrap after recovery"
    | Ok (Read.Multi_account multi_account) ->
      Alcotest.(check string)
        "external store opens in place without moving it"
        (Unix.realpath dirs.store)
        (Unix.realpath (Read.multi_account_external_store multi_account)))
;;

(* Row 1 again once the log, the store and the install record are deleted and
   the config asks for nothing. The lock file of the log stays: a boot makes
   it anyway. *)
let test_everything_deleted () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    write_config dirs {|{}|};
    Sys.remove (L.path_of_base_path ~base_path:dirs.base);
    Sys.remove dirs.store;
    Sys.remove (install_record_file dirs);
    write_config dirs {|{}|};
    check_decision "fresh again -> auto bootstrap" Read.Boot_auto_bootstrap dirs)
;;

let test_unreadable_config_dir () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_dirs (fun dirs ->
    bootstrap dirs;
    Sys.remove (L.path_of_base_path ~base_path:dirs.base);
    (* A config directory that others can write fails the owner check of the
       install record. The boot cannot tell a rewind from a fresh base path, and
       says why instead of calling it a rewind. *)
    Unix.chmod dirs.config 0o770;
    let i = input dirs in
    match Read.decide i with
    | Read.Stop (Read.Refuse (B.External_store_unreadable _, []) as stop) ->
      Alcotest.(check int) "one message" 0 (List.length (snd (messages dirs i stop)))
    | other -> Alcotest.failf "expected the store to be unreadable, got %s" (decision_label other))
;;

(* The same refusal on a base path that never had a bootstrap: the boot reads
   the install record on every boot, so it cannot tell this base path from one
   restored to before its bootstrap. masc makes the directory 0700. *)
let test_config_dir_others_can_write_without_record () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_dirs (fun dirs ->
    Unix.mkdir dirs.config 0o700;
    Unix.chmod dirs.config 0o770;
    match Read.decide (input dirs) with
    | Read.Stop (Read.Refuse (B.External_store_unreadable _, [])) -> ()
    | other -> Alcotest.failf "expected the store to be unreadable, got %s" (decision_label other))
;;

let write_log_line dirs line = write_file (L.path_of_base_path ~base_path:dirs.base) (line ^ "\n")

(* A single-user boot of a base path that has never had a log or a store makes
   no directory and no lock file. *)
let test_boot_writes_nothing () =
  with_dirs (fun dirs ->
    let auth_dir = Filename.dirname (L.path_of_base_path ~base_path:dirs.base) in
    check_decision "no files" Read.Boot_auto_bootstrap dirs;
    Alcotest.(check bool) "no auth directory" false (Sys.file_exists auth_dir);
    write_config dirs {|{}|};
    check_decision "a config" Read.Boot_auto_bootstrap dirs;
    Alcotest.(check (list string)) "only the config" [ "config.json" ] (Array.to_list (Sys.readdir auth_dir)))
;;

let test_corrupt_log () =
  with_dirs (fun dirs ->
    write_log_line dirs "not a record";
    match Read.decide (input dirs) with
    | Read.Stop (Read.Refuse (B.Authorization_log_unreadable _, [])) -> ()
    | other -> Alcotest.failf "expected an unreadable log, got %s" (decision_label other))
;;

let test_corrupt_store () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    Sys.remove (L.path_of_base_path ~base_path:dirs.base);
    Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 dirs.store (fun channel ->
      Out_channel.output_string channel "not an entry\n");
    match Read.decide (input dirs) with
    | Read.Stop (Read.Refuse (B.External_store_unreadable _, [])) -> ()
    | other -> Alcotest.failf "expected an unreadable store, got %s" (decision_label other))
;;

let test_store_gone () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    write_config dirs {|{}|};
    let store_dir = Filename.dirname dirs.store in
    (* The store, its lock file, and the directory that held them. *)
    remove_tree store_dir;
    (* Row 8 with an absent mark: the record points where no store is. *)
    check_decision "row 8" (Read.Stop Read.Authorization_uncertain) dirs;
    Alcotest.(check bool) "no store directory made" false (Sys.file_exists store_dir))
;;

let test_log_of_another_bootstrap () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    write_config dirs {|{}|};
    (* The log of another installation: its first record is not the one the
       store committed. *)
    let body =
      match Authz_mode_event.to_body { Authz_mode_event.event = Authz_mode_event.Fresh_bootstrap; workspace_id = workspace } with
      | Ok body -> body
      | Error error -> Alcotest.failf "fixture body refused: %s" (Authz_body.error_to_string error)
    in
    let record =
      match
        R.make ~head:R.genesis ~at_ms:(at_ms + 1) ~author:Authz_records.Author.Local_operator ~kind:R.Kind.Mode_event ~body
      with
      | Ok record -> record
      | Error _ -> Alcotest.fail "fixture record refused"
    in
    write_log_line dirs (R.to_line record);
    let i = input dirs in
    let stop = Read.Authorization_uncertain in
    Alcotest.check decision "row 8" (Read.Stop stop) (Read.decide i);
    (match Read.boot ~base_path:dirs.base ~config_dir:(Some dirs.config) with
     | Ok (Read.Needs_auto_bootstrap _ | Read.Multi_account (_ : Read.multi_account)) ->
       Alcotest.fail "row 8 booted"
     | Error (first, rest) ->
       Alcotest.(check (list string))
         "the entry of the boot stops with every line of the judgment"
         (let expected_first, expected_rest = messages dirs i stop in
          expected_first :: expected_rest)
         (first :: rest));
    match i.B.high_water with
    | B.Judged (Authz_high_water.Mismatch (first, rest)) ->
      Alcotest.(check (list string))
        "the message names each reason of the mismatch"
        (List.map
           (fun reason ->
             "the external store does not match the authorization log: "
             ^ Authz_high_water.reason_to_string reason)
           (first :: rest))
        (snd (messages dirs i stop))
    | B.Judged (Authz_high_water.Absent | Authz_high_water.Matches) | B.Store_unreadable _ ->
      Alcotest.fail "expected a mismatch")
;;

let test_boot_entry () =
  with_dirs (fun dirs ->
    let boot () = Read.boot ~base_path:dirs.base ~config_dir:(Some dirs.config) in
    (match boot () with
     | Ok (Read.Needs_auto_bootstrap { base_path; login_clients = _ }) ->
       Alcotest.(check string) "fresh base path needs auto bootstrap" dirs.base base_path
     | Ok (Read.Multi_account _) -> Alcotest.fail "fresh workspace booted Multi_account directly"
     | Error (first, _) -> Alcotest.failf "fresh workspace refused: %s" first);
    write_config dirs {|{}|};
    match boot () with
    | Ok (Read.Needs_auto_bootstrap { base_path; login_clients = _ }) ->
      Alcotest.(check string) "Multi_account fresh needs auto bootstrap" dirs.base base_path
    | Ok (Read.Multi_account _) -> Alcotest.fail "unbootstrapped Multi_account booted directly"
    | Error (first, _) -> Alcotest.failf "refused: %s" first)
;;

let test_boot_slack_apps () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    let base_path = dirs.base in
    let config = {|{"slack_apps":{"A1":{
      "client_id":"office",
      "redirect_uri":"https://masc.example/auth/slack/link/callback",
      "client_secret_env":"OFFICE_SECRET"
    }}}|} in
    write_config dirs config;
    let installation =
      match Read.boot ~base_path ~config_dir:(Some dirs.config) with
      | Ok (Read.Multi_account multi_account) -> multi_account
      | Ok (Read.Needs_auto_bootstrap _) -> Alcotest.fail "unexpected auto bootstrap"
      | Error (first, _) -> Alcotest.fail first
    in
    let clients () =
      match Read.read_login_clients ~base_path with
      | Ok clients -> clients
      | Error refusal -> Alcotest.fail (B.refusal_to_string refusal)
    in
    let expected = (clients ()).slack_apps in
    Alcotest.(check (list (pair string string))) "app login clients used for preflight"
      [ "A1", "office" ] (List.map (fun (app, client) -> app, client.Masc_domain.client_id) expected);
    write_config dirs {|{}|};
    Alcotest.(check bool) "next preflight reads the changed file" true ((clients ()).slack_apps = []);
    Alcotest.(check bool) "the boot keeps the clients it judged" true
      ((Read.multi_account_login_clients installation).slack_apps = expected))
;;

let test_boot_multi_account () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    write_config dirs {|{}|};
    (match Read.boot ~base_path:dirs.base ~config_dir:(Some dirs.config) with
     | Error (first, _) -> Alcotest.failf "refused: %s" first
     | Ok (Read.Needs_auto_bootstrap _) -> Alcotest.fail "bootstrapped workspace asked for auto bootstrap"
     | Ok (Read.Multi_account multi_account) ->
       Alcotest.(check string) "the base path" dirs.base (Read.multi_account_base_path multi_account);
       Alcotest.(check string)
         "the external store of the install record"
         (Unix.realpath dirs.store)
         (Unix.realpath (Read.multi_account_external_store multi_account)));
    List.iter
      (fun (label, config, refusal) ->
        write_config dirs config;
        match Read.boot ~base_path:dirs.base ~config_dir:(Some dirs.config) with
        | Ok (Read.Needs_auto_bootstrap _ | Read.Multi_account (_ : Read.multi_account)) ->
          Alcotest.failf "booted with %s" label
        | Error (first, (_ : string list)) ->
          Alcotest.(check string) ("the reason of " ^ label) (B.refusal_to_string refusal) first)
      [ ( "a removed key"
        , {|{"enabled":false}|}
        , B.Config_unreadable {|auth_config_of_yojson fields mismatch (unknown=[enabled])|} )
      ; ( "a login client that does not decode"
        , {|{"github":{"client_id":"","redirect_uri":"https://masc.example/callback"}}|}
        , B.Config_unreadable {|auth_config_of_yojson: field "github": field "client_id" is empty|} )
      ])
;;

(* A host tool works on both fresh and active Multi_account workspaces without
   opening authz.jsonl, and still refuses a config.json that does not decode or
   an invalid config_dir. *)
let test_tool () =
  with_dirs (fun dirs ->
    let tool () = Read.tool ~base_path:dirs.base ~config_dir:(Some dirs.config) in
    let auth_dir = Filename.dirname (L.path_of_base_path ~base_path:dirs.base) in
    Alcotest.(check bool) "nothing set up" true (Result.is_ok (tool ()));
    Alcotest.(check bool) "no auth directory" false (Sys.file_exists auth_dir);
    write_config dirs {|{}|};
    Alcotest.(check bool) "a workspace with a config admitted for host tool" true (Result.is_ok (tool ()));
    bootstrap dirs;
    let listing () = List.sort String.compare (Array.to_list (Sys.readdir auth_dir)) in
    let before = listing () in
    Alcotest.(check bool) "bootstrapped workspace admitted without opening log" true (Result.is_ok (tool ()));
    Alcotest.(check (list string)) "no file opened or made" before (listing ());
    write_config dirs {|{"account_mode":"Single_user"}|};
    Alcotest.(check bool) "a config that does not decode refused by tool" true (Result.is_error (tool ())))
;;

let test_log_without_mode_event () =
  with_dirs (fun dirs ->
    let body =
      match Authz_body.of_yojson (`Assoc [ "note", `String "repair" ]) with
      | Ok body -> body
      | Error error -> Alcotest.failf "fixture body refused: %s" (Authz_body.error_to_string error)
    in
    let record =
      match
        R.make
          ~head:R.genesis
          ~at_ms
          ~author:Authz_records.Author.Local_operator
          ~kind:R.Kind.Local_recovery
          ~body
      with
      | Ok record -> record
      | Error _ -> Alcotest.fail "fixture record refused"
    in
    write_file (L.path_of_base_path ~base_path:dirs.base) (R.to_line record ^ "\n");
    match Read.decide (input dirs) with
    | Read.Stop (Read.Refuse (B.Authorization_log_unreadable _, [])) -> ()
    | other -> Alcotest.failf "expected an unreadable log, got %s" (decision_label other))
;;

(* A record that the local operator appends to the log by hand, in the chain
   and with no word to the external store: what a process other than masc
   leaves. *)
let append_by_hand dirs ~at_ms ~kind ~body =
  let path = L.path_of_base_path ~base_path:dirs.base in
  match L.open_at_start ~path ~init:() ~step:(fun () _record -> (Ok () : (unit, unit) result)) with
  | Error _ -> Alcotest.fail "the log did not open"
  | Ok (log, (), _recovered) ->
    let appended =
      L.with_writer log (fun writer head ->
        match R.make ~head ~at_ms ~author:Authz_records.Author.Local_operator ~kind ~body with
        | Error _ -> Alcotest.fail "fixture record refused"
        | Ok record -> L.append writer [ record ])
    in
    (match appended with
     | Ok (Ok _) -> ()
     | Ok (Error error) -> Alcotest.failf "the record was not appended: %s" (L.append_error_to_string error)
     | Error _ -> Alcotest.fail "the log stopped")
;;

(* A record in the chain after the bootstrap, of a kind that no layer reads. The
   store matches the log, so the fold of the log is what refuses it, at its
   line, for its kind. *)
let test_record_after_the_bootstrap () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    write_config dirs {|{}|};
    let body =
      match Authz_body.of_yojson (`Assoc [ "note", `String "repair" ]) with
      | Ok body -> body
      | Error error -> Alcotest.failf "fixture body refused: %s" (Authz_body.error_to_string error)
    in
    let path = L.path_of_base_path ~base_path:dirs.base in
    append_by_hand dirs ~at_ms:(at_ms + 1) ~kind:R.Kind.Local_recovery ~body;
    let expected =
      L.open_error_to_string
        Authz_state.refusal_to_string
        (L.Fold_refused { path; line_number = 2; reason = Authz_state.Kind_not_read R.Kind.Local_recovery })
    in
    (match (input dirs).B.log_mode with
     | B.Log_unreadable detail -> Alcotest.(check string) "the line and the kind" expected detail
     | B.No_mode_event | B.Made_multi_account | B.Made_off (_ : Authz_state.t) ->
       Alcotest.fail "expected an unreadable log");
    check_refused_by "a record that no layer reads" log_unreadable dirs)
;;

(* A mode event that someone appended to the log without masc. The store
   answered the events before it and not this one, so the two files hold
   different epochs (design 5.1) and the boot does not take the mode the log
   ends in: a [Reactivate] does not bring back the accounts that were turned
   off, and an [Off] does not make a multi-account installation a single
   user. *)
let append_mode_event dirs ~at_ms event =
  match Authz_mode_event.to_body { Authz_mode_event.event; workspace_id = workspace } with
  | Error error -> Alcotest.failf "fixture body refused: %s" (Authz_body.error_to_string error)
  | Ok body -> append_by_hand dirs ~at_ms ~kind:R.Kind.Mode_event ~body
;;

let a_config = {|{}|}

let test_mode_event_appended_by_hand () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    turn_off dirs;
    append_mode_event dirs ~at_ms:(at_ms + 2) Authz_mode_event.Reactivate;
    (match (input dirs).B.log_mode with
     | B.Made_multi_account -> ()
     | B.Log_unreadable _ | B.No_mode_event | B.Made_off (_ : Authz_state.t) ->
       Alcotest.fail "the log does not end in Multi_account");
    write_config dirs a_config;
    check_decision
      "a Reactivate that the store did not answer"
      (Read.Stop Read.Authorization_uncertain)
      dirs);
  with_dirs (fun dirs ->
    bootstrap dirs;
    append_mode_event dirs ~at_ms:(at_ms + 1) Authz_mode_event.Off;
    write_config dirs a_config;
    check_decision
      "an Off that the store did not answer"
      (Read.Stop (Read.Refuse (B.Accounts_turned_off, [])))
      dirs)
;;

(* ---- whether a file is there ---- *)

let presence_label = function
  | Authz_presence.Not_there -> "not there"
  | Authz_presence.There -> "there"
  | Authz_presence.Cannot_check _ -> "cannot check"
;;

let check_presence name expected path =
  Alcotest.(check string) name expected (presence_label (Authz_presence.of_path path))
;;

let test_presence () =
  with_dirs (fun dirs ->
    let at name = Filename.concat (Filename.dirname dirs.base) name in
    check_presence "nothing" "not there" (at "missing");
    check_presence "below a missing directory" "not there" (Filename.concat (at "missing") "file");
    write_file (at "file") "x";
    check_presence "a file" "there" (at "file");
    Unix.symlink (at "nowhere") (at "dangling");
    check_presence "a dangling link itself" "there" (at "dangling");
    check_presence "below a dangling link" "cannot check" (Filename.concat (at "dangling") "file");
    check_presence
      "two levels below a dangling link"
      "cannot check"
      (Filename.concat (Filename.concat (at "dangling") "dir") "file");
    Unix.mkdir (at "real") 0o700;
    Unix.symlink (at "real") (at "resolving");
    check_presence "below a link that resolves" "not there" (Filename.concat (at "resolving") "file");
    check_presence "a NUL byte" "cannot check" (at "file\000x");
    if Unix.geteuid () <> 0
    then (
      Unix.mkdir (at "closed") 0o700;
      Unix.chmod (at "closed") 0o000;
      check_presence "below a directory that cannot be searched" "cannot check" (Filename.concat (at "closed") "file")))
;;

(* A restore of the base path from before its bootstrap, with the directory of
   the store behind a link to a volume that is not mounted. The store may be
   there, so the boot does not call it absent. *)
let test_store_behind_a_dangling_link () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    Sys.remove (L.path_of_base_path ~base_path:dirs.base);
    let store_dir = Filename.dirname dirs.store in
    remove_tree store_dir;
    Unix.symlink (Filename.concat (Filename.dirname store_dir) "unmounted") store_dir;
    check_refused_by "a dangling link on the way to the store" store_unreadable dirs)
;;

(* The same for the directory of the log. config.json is in that directory too,
   so nothing else would show that the base path was set up. *)
let test_log_behind_a_dangling_link () =
  with_dirs (fun dirs ->
    let auth_dir = Filename.dirname (L.path_of_base_path ~base_path:dirs.base) in
    Fs_compat.mkdir_p (Filename.dirname auth_dir);
    Unix.symlink (Filename.concat (Filename.dirname dirs.base) "unmounted") auth_dir;
    check_refused_by "a dangling link on the way to the log" log_unreadable dirs)
;;

let test_log_cannot_be_checked () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_dirs (fun dirs ->
    write_config dirs {|{}|};
    Unix.chmod (Filename.dirname (L.path_of_base_path ~base_path:dirs.base)) 0o000;
    check_refused_by "an auth directory that cannot be searched" log_unreadable dirs)
;;

(* Something other than a file where the log is: the check calls it there, and
   the open refuses it. *)
let test_not_a_file_where_the_log_is () =
  with_dirs (fun dirs ->
    let log = L.path_of_base_path ~base_path:dirs.base in
    Fs_compat.mkdir_p log;
    check_refused_by "a directory" log_unreadable dirs;
    Unix.rmdir log;
    Unix.symlink (Filename.concat dirs.base "nowhere") log;
    check_refused_by "a dangling link" log_unreadable dirs)
;;

(* A restore of the base path from before its bootstrap, with an install record
   whose store path ends in a separator and a dangling link where the store was.
   [lstat] follows the link behind the last separator and answers ENOENT, and
   [Filename.dirname] steps over that name, so a reader that took the path as
   it is would find no store and boot as a single user. *)
let test_record_with_a_separator_at_the_end () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    Sys.remove (L.path_of_base_path ~base_path:dirs.base);
    Sys.remove dirs.store;
    Unix.symlink (Filename.concat (Filename.dirname dirs.store) "unmounted") dirs.store;
    write_file
      (install_record_file dirs)
      (Yojson.Safe.to_string
         (`Assoc
             [ "base_path", `String (Unix.realpath dirs.base)
             ; "external_store", `String (dirs.store ^ "/")
             ])
       ^ "\n");
    check_refused_by "a store path that ends in a separator" store_unreadable dirs)
;;

(* The store is judged against the log, so a log that cannot be read leaves the
   store unjudged as well. The decision stops at the log first, so the column is
   checked on the input. *)
let test_corrupt_log_beside_a_store () =
  with_dirs (fun dirs ->
    bootstrap dirs;
    (match (input dirs).B.high_water with
     | B.Judged Authz_high_water.Matches -> ()
     | B.Judged (Authz_high_water.Absent | Authz_high_water.Mismatch _) ->
       Alcotest.fail "the store of the bootstrap does not match its log"
     | B.Store_unreadable reason -> Alcotest.failf "the store of the bootstrap was not judged: %s" reason);
    write_log_line dirs "not a record";
    check_refused_by "the log is unreadable" log_unreadable dirs;
    match (input dirs).B.high_water with
    | B.Store_unreadable _ -> ()
    | B.Judged _ -> Alcotest.fail "a store was judged against a log that cannot be read")
;;

(* A log with no lines has no mode event. *)
let test_empty_log () =
  with_dirs (fun dirs ->
    write_file (L.path_of_base_path ~base_path:dirs.base) "";
    check_decision "an empty log" Read.Boot_auto_bootstrap dirs)
;;

let () =
  Alcotest.run
    "authz_boot_mode_read"
    [ "config dir", [ Alcotest.test_case "XDG rules" `Quick test_config_dir ]
    ; "presence", [ Alcotest.test_case "of_path" `Quick test_presence ]
    ; ( "config.json"
      , [ Alcotest.test_case "file" `Quick test_config_file
        ; Alcotest.test_case "config check, without the lease" `Quick test_check_config_without_the_lease
        ; Alcotest.test_case "app clients belong to the judged snapshot" `Quick test_boot_slack_apps
        ] )
    ; ( "installations"
      , [ Alcotest.test_case "nothing set up" `Quick test_nothing_set_up
        ; Alcotest.test_case "bootstrapped" `Quick test_bootstrapped
        ; Alcotest.test_case "restored before bootstrap" `Quick test_restored_before_bootstrap
        ; Alcotest.test_case "install record lost" `Quick test_install_record_lost
        ; Alcotest.test_case
            "macos /System/Volumes/Data install record recovery"
            `Quick
            test_macos_data_volume_install_record
        ; Alcotest.test_case "everything deleted" `Quick test_everything_deleted
        ; Alcotest.test_case "turned off" `Quick test_turned_off
        ; Alcotest.test_case "config dir others can write" `Quick test_unreadable_config_dir
        ; Alcotest.test_case "log without a mode event" `Quick test_log_without_mode_event
        ; Alcotest.test_case "record after the bootstrap" `Quick test_record_after_the_bootstrap
        ; Alcotest.test_case "mode event appended by hand" `Quick test_mode_event_appended_by_hand
        ; Alcotest.test_case "a single user boot writes nothing" `Quick test_boot_writes_nothing
        ; Alcotest.test_case "corrupt log" `Quick test_corrupt_log
        ; Alcotest.test_case "corrupt store" `Quick test_corrupt_store
        ; Alcotest.test_case "store gone" `Quick test_store_gone
        ; Alcotest.test_case "log of another bootstrap" `Quick test_log_of_another_bootstrap
        ; Alcotest.test_case "boot entry" `Quick test_boot_entry
        ; Alcotest.test_case "boot entry, multi-account" `Quick test_boot_multi_account
        ; Alcotest.test_case "host tool" `Quick test_tool
        ; Alcotest.test_case "same, with no record" `Quick test_config_dir_others_can_write_without_record
        ; Alcotest.test_case "store behind a dangling link" `Quick test_store_behind_a_dangling_link
        ; Alcotest.test_case
            "record with a separator at the end"
            `Quick
            test_record_with_a_separator_at_the_end
        ; Alcotest.test_case "log behind a dangling link" `Quick test_log_behind_a_dangling_link
        ; Alcotest.test_case "log cannot be checked" `Quick test_log_cannot_be_checked
        ; Alcotest.test_case "not a file where the log is" `Quick test_not_a_file_where_the_log_is
        ; Alcotest.test_case "corrupt log beside a store" `Quick test_corrupt_log_beside_a_store
        ; Alcotest.test_case "empty log" `Quick test_empty_log
        ] )
    ]
;;
