(* RFC a-secret-goes-only-where-its-reader-is, layer 2: a scope's refs.toml
   names values by 1Password reference, the server reads them once with op,
   and a command never reads them again. A fake op logs each call. Layer 3's
   install store reads its references the same way and is tested below. *)

open Alcotest
open Masc
module Ref = Keeper_secret_ref
module Projection = Keeper_secret_projection

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  dir
;;

let rec ensure_dir path =
  if not (Sys.file_exists path)
  then (
    ensure_dir (Filename.dirname path);
    Unix.mkdir path 0o700)
;;

let write_file ?(perm = 0o600) path content =
  ensure_dir (Filename.dirname path);
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] perm path
    (fun oc -> Out_channel.output_string oc content)
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all
let lines path = if Sys.file_exists path then String.split_on_char '\n' (read_file path) |> List.filter (( <> ) "") else []

let contains ~sub text =
  let n = String.length sub in
  let rec loop i = i + n <= String.length text && (String.sub text i n = sub || loop (i + 1)) in
  loop 0
;;

let with_putenv name value f =
  let previous = Sys.getenv_opt name in
  Unix.putenv name value;
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some value -> Unix.putenv name value
      | None -> Unix.unsetenv name)
    f
;;

let keeper = "keeper-a"
let token = "test-token-0123456789"

(* The fake op answers [value-for-<last part>], nothing for a field named
   [empty], a value with a space for [spaced], and fails for [fail]. It
   writes the reference, the token it saw and a variable the server holds
   but must not pass on. *)
let fake_op ~dir =
  let calls = Filename.concat dir "calls" in
  let op = Filename.concat dir "op" in
  write_file ~perm:0o700 op
    (Printf.sprintf
       "#!/bin/sh\n\
        printf '%%s token=%%s leak=%%s\\n' \"$3\" \"${OP_SERVICE_ACCOUNT_TOKEN:-none}\" \"${MASC_TEST_SERVER_ONLY:-none}\" >> %s\n\
        case \"$3\" in\n\
        */fail) echo '[ERROR] could not read secret' >&2; exit 1;;\n\
        */echo-token) echo \"[ERROR] rejected token $OP_SERVICE_ACCOUNT_TOKEN\" >&2; exit 1;;\n\
        */empty) ;;\n\
        */spaced) printf 'pasted value';;\n\
        *) printf 'value-for-%%s' \"${3##*/}\";;\n\
        esac\n"
       (Filename.quote calls));
  op, calls
;;

let with_settings ~op ~token_file f =
  let set name value = Config_boot_overrides.set_typed name (Config_boot_overrides.String value) in
  set Env_config_secret_refs.op_store_name op;
  set Env_config_secret_refs.token_file_store_name token_file;
  Fun.protect
    ~finally:(fun () ->
      Config_boot_overrides.clear Env_config_secret_refs.op_store_name;
      Config_boot_overrides.clear Env_config_secret_refs.token_file_store_name)
    f
;;

let with_eio f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing f
;;

(* A workspace with the fake op and a token file outside it. *)
let setup () =
  let base_path = temp_dir "secret-ref-base-" in
  let outside = temp_dir "secret-ref-op-" in
  let op, calls = fake_op ~dir:outside in
  let token_file = Filename.concat outside "token" in
  write_file token_file (token ^ "\n");
  let scope = Projection.secret_root ~base_path ~keeper_name:keeper in
  base_path, scope, op, calls, token_file
;;

let refs content = "[env]\n" ^ content

let entries ~base_path =
  Projection.env_entries_for_keeper ~base_path ~keeper_name:keeper
;;

let test_parse () =
  let ok text = check bool text true (Result.is_ok (Ref.One_password_ref.parse text)) in
  let bad text = check bool text true (Result.is_error (Ref.One_password_ref.parse text)) in
  ok "op://vault/item/field";
  ok "op://dev vault/my item/a section/field_1";
  ok "op://vault/item/one-time password?attribute=otp";
  bad "vault/item/field";
  bad "op://vault/item";
  bad "op://vault//field";
  bad "op://vault/item/section/sub/field";
  bad "op://vault/item/fi$ld";
  bad "op://vault/item/field?attribute"
;;

let test_parse_refs_file () =
  (match Ref.parse_refs_file (refs "A = \"op://v/i/f\"\nB = \"op://v/i/s/g\"\n") with
   | Ok pairs -> check (list string) "names in order" [ "A"; "B" ] (List.map fst pairs)
   | Error reason -> fail reason);
  let refused content =
    check bool content true (Result.is_error (Ref.parse_refs_file content))
  in
  refused "[files]\nA = \"op://v/i/f\"\n";
  refused (refs "A = 1\n");
  refused (refs "A = \"plain value\"\n");
  (* A secret pasted where its reference belongs is named by its key only. *)
  match Ref.parse_refs_file (refs "PASTED = \"pasted-secret-0123456789\"\n") with
  | Ok _ -> fail "a value that is not a reference must be refused"
  | Error reason ->
    check bool "names the key" true (contains ~sub:"PASTED" reason);
    check bool "never repeats the value" false (contains ~sub:"pasted-secret-0123456789" reason)
;;

let test_read_once_then_never_on_prepare () =
  with_eio @@ fun () ->
  let base_path, scope, op, calls, token_file = setup () in
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  write_file (Filename.concat scope "env/FILE_VALUE") "held-in-a-file\n";
  with_putenv "MASC_TEST_SERVER_ONLY" "server-env" @@ fun () ->
  with_settings ~op ~token_file @@ fun () ->
  let beats = ref 0 in
  let summary, errors =
    Projection.read_refs_at_start ~base_path ~on_read:(fun () -> incr beats)
  in
  check int "one beat per reference" 1 !beats;
  check int "read" 1 summary.Ref.read;
  check int "failed" 0 summary.Ref.failed;
  check int "scope errors" 0 (List.length errors);
  for _ = 1 to 10 do
    match entries ~base_path with
    | Ok got ->
      check (list (pair string string)) "file and reference"
        [ "A", "value-for-a"; "FILE_VALUE", "held-in-a-file" ] got
    | Error reason -> fail reason
  done;
  match lines calls with
  | [ line ] ->
    check bool "token reaches op" true (contains ~sub:("token=" ^ token) line);
    check bool "server env does not reach op" true (contains ~sub:"leak=none" line)
  | other -> failf "op ran %d times, expected once" (List.length other)
;;

let test_failed_ref_refuses_and_is_not_read_again () =
  with_eio @@ fun () ->
  let base_path, scope, op, calls, token_file = setup () in
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/fail\"\n");
  with_settings ~op ~token_file @@ fun () ->
  let summary, _ = Projection.read_refs_at_start ~base_path ~on_read:ignore in
  check int "failed" 1 summary.Ref.failed;
  for _ = 1 to 5 do
    match entries ~base_path with
    | Ok _ -> fail "a failed reference must refuse the Keeper"
    | Error reason ->
      check bool "names the reference" true (contains ~sub:"op://vault/item/fail" reason);
      check bool "carries op's reason" true (contains ~sub:"could not read secret" reason)
  done;
  check int "op ran once" 1 (List.length (lines calls))
;;

let test_same_name_in_file_and_ref_is_refused () =
  with_eio @@ fun () ->
  let base_path, scope, op, _calls, token_file = setup () in
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  write_file (Filename.concat scope "env/A") "file\n";
  with_settings ~op ~token_file @@ fun () ->
  ignore (Projection.read_refs_at_start ~base_path ~on_read:ignore);
  match entries ~base_path with
  | Ok _ -> fail "a name held twice in one scope must be refused"
  | Error reason -> check bool "says both" true (contains ~sub:"both" reason)
;;

let test_ref_added_after_start_is_not_read () =
  with_eio @@ fun () ->
  let base_path, scope, op, calls, token_file = setup () in
  with_settings ~op ~token_file @@ fun () ->
  ignore (Projection.read_refs_at_start ~base_path ~on_read:ignore);
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  (match entries ~base_path with
   | Ok _ -> fail "an unread reference must refuse the Keeper"
   | Error reason -> check bool "not read" true (contains ~sub:"has not been read" reason));
  check int "op never ran" 0 (List.length (lines calls))
;;

let test_token_under_secrets_is_refused () =
  with_eio @@ fun () ->
  let base_path, scope, op, calls, _ = setup () in
  let token_file = Filename.concat scope "files/op-token" in
  write_file token_file token;
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  with_settings ~op ~token_file @@ fun () ->
  let summary, _ = Projection.read_refs_at_start ~base_path ~on_read:ignore in
  check int "failed" 1 summary.Ref.failed;
  check int "op never ran" 0 (List.length (lines calls));
  match entries ~base_path with
  | Ok _ -> fail "a misplaced token must refuse the Keeper"
  | Error reason ->
    List.iter
      (fun sub -> check bool ("names " ^ sub) true (contains ~sub reason))
      [ "service_account_token_file"; ".masc/secrets" ];
    check bool "leaves out where the workspace is" false (contains ~sub:base_path reason)
;;

let test_no_refs_runs_nothing () =
  with_eio @@ fun () ->
  let base_path, scope, _op, _calls, _ = setup () in
  write_file (Filename.concat scope "env/FILE_VALUE") "held-in-a-file\n";
  let summary, errors = Projection.read_refs_at_start ~base_path ~on_read:ignore in
  check int "read" 0 summary.Ref.read;
  check int "failed" 0 summary.Ref.failed;
  check int "errors" 0 (List.length errors)
;;

let test_named_reader_skips_unneeded_refs () =
  with_eio @@ fun () ->
  let base_path, scope, _op, _calls, _ = setup () in
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  write_file (Filename.concat scope "env/GH_TOKEN") "gh-file-token\n";
  match Projection.env_entries_named ~base_path ~keeper_name:keeper ~names:[ "GH_TOKEN" ] with
  | Ok got -> check (list (pair string string)) "only the asked name" [ "GH_TOKEN", "gh-file-token" ] got
  | Error reason -> fail reason
;;


let refused_with ~sub = function
  | Ok _ -> failf "expected a refusal containing %S" sub
  | Error reason -> check bool sub true (contains ~sub reason)
;;

let test_unset_op_refuses () =
  with_eio @@ fun () ->
  let base_path, scope, _op, calls, _ = setup () in
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  let summary, _ = Projection.read_refs_at_start ~base_path ~on_read:ignore in
  check int "failed" 1 summary.Ref.failed;
  check int "op never ran" 0 (List.length (lines calls));
  refused_with ~sub:"one_password.op is not set" (entries ~base_path)
;;

let test_token_readable_by_others_is_refused () =
  with_eio @@ fun () ->
  let base_path, scope, op, calls, token_file = setup () in
  Unix.chmod token_file 0o644;
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  with_settings ~op ~token_file @@ fun () ->
  ignore (Projection.read_refs_at_start ~base_path ~on_read:ignore);
  check int "op never ran" 0 (List.length (lines calls));
  refused_with ~sub:"chmod 600" (entries ~base_path)
;;

let test_op_message_is_masked () =
  with_eio @@ fun () ->
  let base_path, scope, op, _calls, token_file = setup () in
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/echo-token\"\n");
  with_settings ~op ~token_file @@ fun () ->
  ignore (Projection.read_refs_at_start ~base_path ~on_read:ignore);
  match entries ~base_path with
  | Ok _ -> fail "a failed reference must refuse the Keeper"
  | Error reason ->
    check bool "op's reason is kept" true (contains ~sub:"rejected token" reason);
    check bool "the token is masked" false (contains ~sub:token reason)
;;

let test_keeper_file_overrides_base_reference () =
  with_eio @@ fun () ->
  let base_path, scope, op, _calls, token_file = setup () in
  let base = Filename.concat (Filename.dirname scope) "base" in
  write_file (Filename.concat base "refs.toml") (refs "A = \"op://vault/item/a\"\nB = \"op://vault/item/b\"\n");
  write_file (Filename.concat scope "env/A") "keeper-file\n";
  with_settings ~op ~token_file @@ fun () ->
  ignore (Projection.read_refs_at_start ~base_path ~on_read:ignore);
  match entries ~base_path with
  | Ok got ->
    check (list (pair string string)) "keeper scope wins"
      [ "B", "value-for-b"; "A", "keeper-file" ]
      got
  | Error reason -> fail reason
;;

let test_bad_refs_file_is_reported_and_refuses () =
  with_eio @@ fun () ->
  let base_path, scope, _op, calls, _ = setup () in
  write_file (Filename.concat scope "refs.toml") "[files]\nA = \"op://vault/item/a\"\n";
  let _, errors = Projection.read_refs_at_start ~base_path ~on_read:ignore in
  check (list string) "the scope is reported" [ scope ]
    (List.map (fun e -> e.Projection.scope_root) errors);
  check int "op never ran" 0 (List.length (lines calls));
  refused_with ~sub:"only the [env] table" (entries ~base_path)
;;

let test_env_write_over_a_reference_is_refused () =
  with_eio @@ fun () ->
  let base_path, scope, _op, _calls, _ = setup () in
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  refused_with ~sub:"is a reference"
    (Projection.set_env_entry ~base_path ~keeper_name:keeper
       ~scope:Projection.Keeper_secret ~name:"A" ~value:"file");
  check bool "no file written" false (Sys.file_exists (Filename.concat scope "env/A"))
;;

let test_token_never_reaches_keeper_env () =
  with_eio @@ fun () ->
  let base_path, scope, op, _calls, token_file = setup () in
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  with_putenv "OP_SERVICE_ACCOUNT_TOKEN" token @@ fun () ->
  with_settings ~op ~token_file @@ fun () ->
  ignore (Projection.read_refs_at_start ~base_path ~on_read:ignore);
  match Projection.local_env_for_keeper ~base_path ~keeper_name:keeper () with
  | Ok (Some env) ->
    check bool "the reference value is there" true (Array.mem "A=value-for-a" env);
    check bool "no token name" false
      (Array.exists (fun entry -> contains ~sub:"OP_SERVICE_ACCOUNT_TOKEN" entry) env);
    check bool "no token value" false (Array.exists (fun entry -> contains ~sub:token entry) env)
  | Ok None -> fail "no environment"
  | Error reason -> fail reason
;;

let rec files_under dir =
  Sys.readdir dir
  |> Array.to_list
  |> List.concat_map (fun name ->
    let path = Filename.concat dir name in
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR -> files_under path
    | Unix.S_REG -> [ path ]
    | _ -> [])
;;

let test_value_is_masked_and_never_written () =
  with_eio @@ fun () ->
  let base_path, scope, op, _calls, token_file = setup () in
  write_file (Filename.concat scope "refs.toml") (refs "A = \"op://vault/item/a\"\n");
  with_settings ~op ~token_file @@ fun () ->
  ignore (Projection.read_refs_at_start ~base_path ~on_read:ignore);
  ignore (entries ~base_path);
  let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name:keeper in
  let shown = Keeper_secret_redaction.redact_text redaction "echo value-for-a done" in
  check bool "masked" false (contains ~sub:"value-for-a" shown);
  let masc = Common.masc_dir_from_base_path ~base_path in
  List.iter
    (fun path -> check bool path false (contains ~sub:"value-for-a" (read_file path)))
    (files_under masc)
;;

(* RFC §3.3, layer 3: the install store holds the server's own values. A
   record is a file or a reference read with op at start, never both, and an
   empty record answers Not_configured with the place to put it. *)
module Store = Install_secret_store

let write_record ?perm ~base_path record content =
  write_file ?perm (Store.record_path ~base_path record) content
;;

let store_refs ~base_path content =
  write_file (Filename.concat (Store.place ~base_path) "refs.toml") content
;;

let not_configured_place = function
  | Store.Not_configured { place; record = _ } -> Some place
  | Store.Value _ | Store.Read_failed _ -> None
;;

let failed_reason = function
  | Store.Read_failed { reason; record = _; place = _ } -> Some reason
  | Store.Value _ | Store.Not_configured _ -> None
;;

let test_store_empty_record_is_not_configured () =
  let base_path = temp_dir "install-store-" in
  let place = Filename.concat (Common.masc_dir_from_base_path ~base_path) "install-secrets" in
  List.iter
    (fun record ->
       check (option string) (Store.record_name record ^ " names the place") (Some place)
         (not_configured_place (Store.read ~base_path record)))
    Store.all_records;
  write_record ~base_path Store.Hive_usage "\n";
  check (option string) "a blank file names the place" (Some place)
    (not_configured_place (Store.read ~base_path Store.Hive_usage))
;;

let test_store_local_record () =
  let base_path = temp_dir "install-store-" in
  write_record ~base_path Store.Hive_registry "registry-token-0123\n";
  (match Store.read ~base_path Store.Hive_registry with
   | Store.Value { value; source = Store.Local _ } ->
     check string "one final newline is not the value" "registry-token-0123" value
   | Store.Value { source = Store.One_password _; value = _ } | Store.Not_configured _
   | Store.Read_failed _ -> fail "expected the file's value");
  write_record ~perm:0o644 ~base_path Store.Hive_usage "usage-token-0123456789";
  match failed_reason (Store.read ~base_path Store.Hive_usage) with
  | Some reason -> check bool "says chmod" true (contains ~sub:"chmod 600" reason)
  | None -> fail "a record others can read must be refused"
;;

(* A value goes into an HTTP header in layer 1b. After one final newline,
   anything but visible ASCII is refused, and the reason never repeats it. *)
let test_store_value_must_be_visible_ascii () =
  let base_path = temp_dir "install-store-" in
  List.iter
    (fun content ->
       write_record ~base_path Store.Hive_usage content;
       match failed_reason (Store.read ~base_path Store.Hive_usage) with
       | Some reason -> check bool (String.escaped content ^ " is not repeated") false (contains ~sub:"pasted" reason)
       | None -> fail (String.escaped content ^ " must be refused"))
    [ "pasted value\n"; "pasted\tvalue"; "pasted-value\n\n"; "pasted-value\r\r\n"; "pasted-v\xc3\xa4lue"; " \n" ];
  write_record ~base_path Store.Hive_usage "pasted-value\r\n";
  match Store.read ~base_path Store.Hive_usage with
  | Store.Value { value; source = Store.Local _ } -> check string "one final CRLF is not the value" "pasted-value" value
  | Store.Value { source = Store.One_password _; value = _ } | Store.Not_configured _ | Store.Read_failed _ ->
    fail "expected the file's value"
;;

let test_store_refuses_linked_records () =
  let base_path = temp_dir "install-store-" in
  let outside = temp_dir "install-store-target-" in
  let target = Filename.concat outside "token" in
  write_file target "linked-token-0123";
  ensure_dir (Store.place ~base_path);
  Unix.symlink target (Store.record_path ~base_path Store.Hive_registry);
  check bool "a symlink is refused" true
    (Option.is_some (failed_reason (Store.read ~base_path Store.Hive_registry)));
  write_record ~base_path Store.Hive_usage "usage-token-0123";
  Unix.link (Store.record_path ~base_path Store.Hive_usage) (Filename.concat (Store.place ~base_path) "usage-copy");
  check bool "a file with a second link is refused" true
    (Option.is_some (failed_reason (Store.read ~base_path Store.Hive_usage)))
;;

let test_store_refuses_a_file_and_a_reference () =
  let base_path = temp_dir "install-store-" in
  write_record ~base_path Store.Hive_usage "usage-token-0123";
  store_refs ~base_path
    "[records]\nhive_usage = \"op://masc/hive/usage\"\nhive_registry = \"op://masc/hive/registry\"\n";
  (match failed_reason (Store.read ~base_path Store.Hive_usage) with
   | Some reason -> check bool "says both" true (contains ~sub:"both" reason)
   | None -> fail "a record held twice must be refused");
  (match failed_reason (Store.read ~base_path Store.Hive_registry) with
   | Some reason -> check bool "not read" true (contains ~sub:"has not been read" reason)
   | None -> fail "a reference this process never read must be refused");
  store_refs ~base_path "[records]\nhive_other = \"op://masc/hive/other\"\n";
  check bool "an unknown record refuses every record" true
    (List.for_all
       (fun record -> Option.is_some (failed_reason (Store.read ~base_path record)))
       Store.all_records)
;;

let test_store_reference_is_read_once_and_masked () =
  with_eio @@ fun () ->
  let base_path, _scope, op, calls, token_file = setup () in
  store_refs ~base_path "[records]\nhive_registry = \"op://masc/hive/registry-key\"\n";
  write_record ~base_path Store.Hive_usage "usage-file-token-0123\n";
  with_settings ~op ~token_file @@ fun () ->
  (match Store.read_refs_at_start ~base_path ~on_read:ignore with
   | Ok summary -> check int "read" 1 summary.Ref.read
   | Error reason -> fail reason);
  for _ = 1 to 3 do
    match Store.read ~base_path Store.Hive_registry with
    | Store.Value { value; source = Store.One_password _ } ->
      check string "the value op read" "value-for-registry-key" value
    | Store.Value { source = Store.Local _; value = _ } | Store.Not_configured _
    | Store.Read_failed _ -> fail "expected the reference's value"
  done;
  check int "op ran once" 1 (List.length (lines calls));
  let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name:keeper in
  let shown =
    Keeper_secret_redaction.redact_text redaction "registry=value-for-registry-key usage=usage-file-token-0123"
  in
  check bool "the reference's value is masked" false (contains ~sub:"value-for-registry-key" shown);
  check bool "the file's value is masked" false (contains ~sub:"usage-file-token-0123" shown)
;;

let test_store_bad_refs_file_reads_nothing_at_start () =
  with_eio @@ fun () ->
  let base_path, _scope, op, calls, token_file = setup () in
  store_refs ~base_path "[records]\nhive_usage = \"pasted-value-0123\"\n";
  with_settings ~op ~token_file @@ fun () ->
  (match Store.read_refs_at_start ~base_path ~on_read:ignore with
   | Ok _ -> fail "a refs.toml that does not load must be an Error"
   | Error reason ->
     check bool "names the key" true (contains ~sub:"hive_usage" reason);
     check bool "never repeats the value" false (contains ~sub:"pasted-value-0123" reason));
  check int "op never ran" 0 (List.length (lines calls))
;;

(* Op answers nothing: the record is not configured. Op answers a space: the
   record is refused. A record that also has a file: op is not run for it. *)
let test_store_reference_edge_values () =
  with_eio @@ fun () ->
  (let base_path, _scope, op, _calls, token_file = setup () in
   store_refs ~base_path "[records]\nhive_registry = \"op://masc/hive/spaced\"\n";
   with_settings ~op ~token_file @@ fun () ->
   (match Store.read_refs_at_start ~base_path ~on_read:ignore with
    | Ok summary -> check int "the spaced value was read" 1 summary.Ref.read
    | Error reason -> fail reason);
   match failed_reason (Store.read ~base_path Store.Hive_registry) with
   | Some reason -> check bool "the value is not repeated" false (contains ~sub:"pasted" reason)
   | None -> fail "a value with a space must be refused");
  let base_path, _scope, op, calls, token_file = setup () in
  store_refs ~base_path
    "[records]\n\
     hive_registry = \"op://masc/hive/empty\"\n\
     hive_usage = \"op://masc/hive/usage\"\n";
  write_record ~base_path Store.Hive_usage "usage-file-token-0123\n";
  with_settings ~op ~token_file @@ fun () ->
  (match Store.read_refs_at_start ~base_path ~on_read:ignore with
   | Ok summary -> check int "read" 1 summary.Ref.read
   | Error reason -> fail reason);
  check bool "op never ran for the record with a file" false
    (List.exists (contains ~sub:"op://masc/hive/usage") (lines calls));
  check (option string) "an empty value names the place" (Some (Store.place ~base_path))
    (not_configured_place (Store.read ~base_path Store.Hive_registry));
  match failed_reason (Store.read ~base_path Store.Hive_usage) with
  | Some reason -> check bool "says both" true (contains ~sub:"both" reason)
  | None -> fail "a record held twice must be refused"
;;

(* RFC §3: no host path a microVM guest mounts covers the store, and the
   store covers none of them. The mounts are the Apple boot plan the runtime
   builds; the identity folder is the value its caller passes in. The Docker argv is checked end to end in
   test_keeper_sandbox_docker_route. *)
let path_within ~dir path = String.equal path dir || String.starts_with ~prefix:(dir ^ "/") path

let apple_guest_meta () : Keeper_meta_contract.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper; "trace_id", `String ("trace-" ^ keeper) ])
  with
  | Ok meta ->
    { meta with
      sandbox_profile = Keeper_types_profile_sandbox.Micro_vm
    ; microvm_backend = Some Keeper_microvm_backend.Apple_container
    ; sandbox_image = Some "base"
    }
  | Error reason -> fail reason
;;

let small_guest () =
  match Keeper_microvm_guest_size.memory_of_string "2g", Keeper_microvm_guest_size.cpus_of_int 2 with
  | Ok memory, Ok cpus -> { Keeper_microvm_guest_size.memory; cpus }
  | Error detail, (Ok _ | Error _) | Ok _, Error detail -> fail detail
;;

let test_store_is_apart_from_microvm_mounts () =
  with_eio @@ fun () ->
  let base_path = temp_dir "install-store-" in
  ensure_dir (Config_dir_resolver.config_root_path_for_base_path ~base_path);
  let place = Store.place ~base_path in
  let runtime =
    Keeper_turn_sandbox_runtime_record.create ~config:(Workspace.default_config base_path)
      ~meta:(apple_guest_meta ()) ~image:(Ok "fixture:image") ()
  in
  let plan =
    Keeper_turn_sandbox_runtime_start_failure.requested_apple_plan runtime
      ~network:Keeper_microvm_boot_plan.Network_none ~image:"fixture:image"
      ~guest_size:(small_guest ())
      ~identity_host_dir:
        (Keeper_microvm_github_identity.host_path ~base_path ~keeper_name:keeper
           ~backend:Keeper_microvm_backend.Apple_container ~network_mode:runtime.network_mode)
      ~environment:[]
      ~stable_labels:[]
  in
  match plan with
  | Error failure -> fail (Keeper_turn_sandbox_runtime_start_failure.microvm_start_failure_message failure)
  | Ok plan ->
    let sources =
      List.filter_map
        (function
          | Keeper_microvm_boot_plan.Host_dir { source; destination = _; read_only = _ } -> Some source
          | Keeper_microvm_boot_plan.Named_volume _ | Keeper_microvm_boot_plan.Tmpfs _ -> None)
        plan.Keeper_microvm_boot_plan.mounts
    in
    check int "identity, shim, shim config" 3 (List.length sources);
    List.iter
      (fun source ->
         check bool (source ^ " and the store are apart") false
           (path_within ~dir:source place || path_within ~dir:place source))
      sources
;;

let () =
  run
    "keeper_secret_ref"
    [ ( "parse"
      , [ test_case "references" `Quick test_parse
        ; test_case "refs.toml" `Quick test_parse_refs_file
        ] )
    ; ( "read"
      , [ test_case "once at start, never on prepare" `Quick test_read_once_then_never_on_prepare
        ; test_case "a failed ref refuses and is not read again" `Quick
            test_failed_ref_refuses_and_is_not_read_again
        ; test_case "a name in env/ and refs.toml is refused" `Quick
            test_same_name_in_file_and_ref_is_refused
        ; test_case "a ref added after start is not read" `Quick
            test_ref_added_after_start_is_not_read
        ; test_case "a token under secrets/ is refused" `Quick test_token_under_secrets_is_refused
        ; test_case "no refs runs nothing" `Quick test_no_refs_runs_nothing
        ; test_case "a named reader skips refs it does not need" `Quick
            test_named_reader_skips_unneeded_refs
        ; test_case "a value is masked and never written" `Quick
            test_value_is_masked_and_never_written
        ; test_case "an unset op refuses" `Quick test_unset_op_refuses
        ; test_case "a token others can read is refused" `Quick
            test_token_readable_by_others_is_refused
        ; test_case "op's message is masked" `Quick test_op_message_is_masked
        ; test_case "a keeper file overrides a base reference" `Quick
            test_keeper_file_overrides_base_reference
        ; test_case "a bad refs.toml is reported and refuses" `Quick
            test_bad_refs_file_is_reported_and_refuses
        ; test_case "an env write over a reference is refused" `Quick
            test_env_write_over_a_reference_is_refused
        ; test_case "the token never reaches the keeper env" `Quick
            test_token_never_reaches_keeper_env
        ] )
    ; ( "install store"
      , [ test_case "an empty record names the place" `Quick
            test_store_empty_record_is_not_configured
        ; test_case "a file record" `Quick test_store_local_record
        ; test_case "a value is visible ASCII" `Quick test_store_value_must_be_visible_ascii
        ; test_case "a linked record is refused" `Quick test_store_refuses_linked_records
        ; test_case "a file and a reference are refused" `Quick
            test_store_refuses_a_file_and_a_reference
        ; test_case "a reference is read once and masked" `Quick
            test_store_reference_is_read_once_and_masked
        ; test_case "a bad refs.toml reads nothing at start" `Quick
            test_store_bad_refs_file_reads_nothing_at_start
        ; test_case "empty, spaced and doubly held references" `Quick
            test_store_reference_edge_values
        ; test_case "the place is apart from microVM mounts" `Quick
            test_store_is_apart_from_microvm_mounts
        ] )
    ]
;;
