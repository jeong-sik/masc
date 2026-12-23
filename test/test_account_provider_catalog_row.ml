(* RFC account-provider-speaks-as-a-catalog-row: two Anthropic accounts, each
   its own [providers.<id>] with its own key, name the catalog row [claude]
   with [catalog-provider]. The catalog answers for both; the accounts stay
   apart in admission and quota. *)

open Alcotest
open Masc

module Registry = Runtime_exact_output_registry

let require_ok label = function Ok value -> value | Error _ -> fail label
let contains haystack needle =
  let n = String.length needle and h = String.length haystack in
  let rec at i = i + n <= h && (String.equal (String.sub haystack i n) needle || at (i + 1)) in
  at 0
;;
let lane_id = "librarian_exact"
let key_a = "MASC_TEST_CLAUDE_A_KEY"
let key_b = "MASC_TEST_CLAUDE_B_KEY"
let key_c = "MASC_TEST_CLAUDE_C_KEY"
let haiku = "claude-haiku-5-5"
let runtime_id ?(model = haiku) name = name ^ "." ^ model
let slot_a = runtime_id "claude_a"
let slot_b = runtime_id "claude_b"

(* The tables of an account, and the step that calls it. *)
type account = { tables : string; step : string }

let step ?(model = haiku) ~service name =
  Printf.sprintf "{ service = %S, model = %S, accounts = [%S] }" service model name
;;

let api = "https://api.anthropic.com"

(* An account answers for the catalog row it speaks as, or for a service of its
   own name. Its key is in the environment under [key], or in [key_file]. *)
let account ?speaks_as ?(extra = "") ?(endpoint = api) ?key_file name key =
  { tables =
      Printf.sprintf {|[providers.%s]
protocol = "messages-http"
endpoint = %S
exact-body-timeout-s = 1200.0
%s
%s
[providers.%s.credentials]
%s
|}
        name
        endpoint
        (Option.fold ~none:"" ~some:(Printf.sprintf "catalog-provider = %S") speaks_as)
        extra
        name
        (match key_file with
         | None -> Printf.sprintf "type = \"env\"\nkey = %S" key
         | Some path -> Printf.sprintf "type = \"file\"\npath = %S" path)
  ; step = step ~service:(Option.value speaks_as ~default:name) name
  }
;;

let steps accounts =
  Printf.sprintf "steps = [%s]"
    (String.concat ", " (List.map (fun (account : account) -> account.step) accounts))
;;

(* The runtime ids a lane may list instead. *)
let slots ids =
  Printf.sprintf "slots = [%s]" (String.concat ", " (List.map (Printf.sprintf "%S") ids))
;;

let lane_table lane models =
  Printf.sprintf
    "[runtime.exact_output_lanes.%s]\n%s\nmax_output_tokens = 4096\n"
    lane
    models
;;

let claude_a = account "claude_a" key_a ~speaks_as:"claude"
let claude_b = account "claude_b" key_b ~speaks_as:"claude"

(* One order calls every account. Every required lane and [lane_id] name
   [models], both accounts unless a test says otherwise; [lanes] says what one
   of them names, or adds a lane. *)
let runtime_toml ?(a = claude_a) ?(b = claude_b) ?(others = []) ?(models = steps [ a; b ])
    ?(lanes = []) () =
  let declared = List.sort_uniq String.compare (lane_id :: Standalone_lane.required_ids) in
  let accounts = a :: b :: others in
  String.concat "\n"
    ([ Printf.sprintf "[runtime]\ndefault = \"main\"\n\n[runtime.orders.main]\n%s\n" (steps accounts) ]
     @ List.map (fun (account : account) -> account.tables) accounts
     @ List.map
         (fun lane -> lane_table lane (Option.value (List.assoc_opt lane lanes) ~default:models))
         declared
     @ List.filter_map
         (fun (lane, models) ->
            if List.mem lane declared then None else Some (lane_table lane models))
         lanes)
;;

let with_fixture f =
  Adopted_workspace.with_adopted None @@ fun () ->
  Masc_test_deps.with_process_env key_a (Some "synthetic-no-network-a") @@ fun () ->
  Masc_test_deps.with_process_env key_b (Some "synthetic-no-network-b") @@ fun () ->
  let workspace = Filename.temp_dir "account-catalog-row-" "" in
  let root = Config_dir_resolver.base_path_config_root ~cwd:workspace workspace in
  Masc_test_deps.with_workspace workspace @@ fun () ->
  let previous_runtime = Runtime.For_testing.snapshot () in
  let previous_startup = Runtime_startup_state.get () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Runtime.unpublish_exact_output_registry () |> require_ok "unpublish fixture registry";
    Runtime.For_testing.restore previous_runtime;
    Runtime_startup_state.set previous_startup;
    Llm_provider.Catalog_snapshot.publish previous_catalog;
    Fs_compat.remove_tree workspace) @@ fun () ->
  Llm_provider.Catalog_snapshot.reset ();
  Fs_compat.mkdir_p root;
  let path = Filename.concat root "runtime.toml" in
  f ~path
;;

let boot ~path text =
  Fs_compat.save_file path text;
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error detail -> failf "runtime initialization: %s" detail);
  Server_runtime_bootstrap.publish_exact_output_registry ()
;;

let load ~path text =
  Fs_compat.save_file path text;
  Runtime.load_list ~config_path:path
;;

let selected_slots registry lane =
  match Registry.resolve_lane registry ~lane_id:lane with
  | Ok resolved -> List.map Registry.lane_slot_id resolved.slots
  | Error _ -> failf "lane %s must resolve" lane
;;

(* Without the key the same two accounts are dropped from every Exact lane at
   boot; with it both are slots, in the declared order, and nothing is
   rejected. *)
let test_accounts_of_a_catalog_row_are_exact_slots () =
  with_fixture @@ fun ~path ->
  boot ~path (runtime_toml ());
  let registry = Registry.current () |> require_ok "published registry" in
  check (list string) "both accounts are slots of the lane" [ slot_a; slot_b ]
    (selected_slots registry lane_id);
  check (list string) "no slot is rejected" []
    (List.map (fun (slot : Registry.rejected_slot) -> slot.slot_id)
       (Registry.rejected_slots registry))
;;

(* What an operator writes for an account the catalog does not know: the
   dialect by hand, and the model described in the service's table, or the
   step is refused. *)
let manual name key =
  let written = account name key ~extra:"kind = \"anthropic\"\nrequest-path = \"/v1/messages\"" in
  { written with
    tables =
      written.tables
      ^ Printf.sprintf {|
[runtime.services.%s.models.%s]
max-context = 200000
tools-support = false
[runtime.services.%s.models.%s.capabilities]
supports-system-prompt = true
|} name haiku name haiku
  }
;;

let test_accounts_without_the_key_are_not_exact_slots () =
  with_fixture @@ fun ~path ->
  let text =
    runtime_toml ~a:(manual "claude_a" key_a) ~b:(manual "claude_b" key_b)
      ~models:(slots [ slot_a; slot_b ]) ()
  in
  (* The runtimes load, so Keeper turns can use them, but the catalog has no
     row for either account: every lane is left with no slot and the required
     lanes refuse the registry. *)
  match boot ~path text with
  | () -> fail "the registry published with no slot the catalog can admit"
  | exception Env_config_core.Config_error message ->
    check bool "the runtimes loaded" true
      (Option.is_some (Runtime.get_runtime_by_id slot_a)
       && Option.is_some (Runtime.get_runtime_by_id slot_b));
    check bool "a required lane has no admitted slot" true
      (contains message "has no admitted target")
;;

(* Admission keeps one allowance per key. Two accounts of one catalog row may
   declare different seats, because each has its own key; two that sign in with
   one key may not. *)
let test_two_accounts_of_one_row_admit_apart () =
  with_fixture @@ fun ~path ->
  let text ~key_of_b =
    runtime_toml
      ~a:(account "claude_a" key_a ~speaks_as:"claude" ~extra:"max-concurrent = 2")
      ~b:(account "claude_b" key_of_b ~speaks_as:"claude" ~extra:"max-concurrent = 3")
      ()
  in
  (match load ~path (text ~key_of_b:key_b) with
   | Ok _ -> ()
   | Error failure ->
     failf "two accounts with their own seats must load: %s"
       (Runtime_config_error.to_diagnostic_text ~config_path:path failure));
  match load ~path (text ~key_of_b:key_a) with
  | Error (Runtime_config_error.Admission_allowances_disagree _) -> ()
  | Error failure ->
    failf "refused for another reason: %s"
      (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
  | Ok _ -> fail "one key declared with two seat counts must be refused"
;;

let test_a_spent_account_leaves_the_other_open () =
  with_fixture @@ fun ~path ->
  boot ~path (runtime_toml ());
  let scope id =
    match Runtime.get_runtime_by_id id with
    | Some runtime -> runtime.Runtime_instance.quota_scope
    | None -> failf "runtime %s must load" id
  in
  let now = Unix.gettimeofday () in
  Runtime_quota_window.note_exhausted ~scope:(scope slot_a)
    ~source:Runtime_quota_window.Payment_refused ~resets_at:(now +. 3600.0);
  check bool "the spent account rests" true
    (Runtime_quota_window.is_exhausted ~scope:(scope slot_a) ~now);
  check bool "the other account of the same row does not" false
    (Runtime_quota_window.is_exhausted ~scope:(scope slot_b) ~now)
;;

(* As the server comes up, past what it cannot use. *)
let start ~path label text =
  Fs_compat.save_file path text;
  match Runtime.init_default_degraded_report ~config_path:path with
  | Ok (Runtime.Initialized | Initialized_degraded _) ->
    Server_runtime_bootstrap.publish_exact_output_registry ()
  | Error error ->
    failf "%s kept the server down: %s" label (Runtime.strict_init_error_to_string error)
;;

let save ~path text = Runtime.validate_config_text ~runtime_config_path:path text
let no_such_key ~path = Filename.concat (Filename.dirname path) "no-such-key"

(* A key file somebody moved, or an address an older build took, is no change of
   the settings: the server that starts next finds it. The jobs and the chats go
   on with the other accounts, and so does every save but the one that writes
   the fault. *)
let test_an_account_at_fault_costs_only_itself () =
  with_fixture @@ fun ~path ->
  Masc_test_deps.with_process_env key_c (Some "synthetic-no-network-c") @@ fun () ->
  let slot_c = runtime_id "claude_c" in
  let settings ?key_file ?endpoint () =
    let seats count = Printf.sprintf "max-concurrent = %d" count in
    runtime_toml
      ~a:(account "claude_a" key_a ~speaks_as:"claude" ~extra:(seats 2) ?key_file)
      ~b:(account "claude_b" key_b ~speaks_as:"claude" ~extra:(seats 3) ?key_file ?endpoint)
      ~others:[ account "claude_c" key_c ~speaks_as:"claude" ]
      ~lanes:[ lane_id, slots [ slot_a; slot_b; slot_c ] ]
      ()
  in
  List.iter
    (fun (label, at_fault, slots, named) ->
       start ~path label at_fault;
       let registry = Registry.current () |> require_ok "published registry" in
       check (list string) (label ^ ": the job calls the others") slots
         (selected_slots registry lane_id);
       let config = Runtime_toml.parse_string at_fault |> require_ok "the settings parse" in
       check (option (list string)) (label ^ ": setup says the same of the job") (Some slots)
         (List.assoc_opt lane_id (Runtime.called_by_jobs config));
       check (list string) (label ^ ": the server says which account") named
         (List.map
            (fun at_fault ->
               (Runtime_config_error.error_of_account_fault
                  (Runtime_account_admission.by_provider_id at_fault)).path)
            (Runtime.accounts_passed_over ()));
       (match save ~path (at_fault ^ "\n[runtime.assignments]\nmoved = \"main\"\n") with
        | Ok () -> ()
        | Error detail -> failf "%s kept a Keeper where it was: %s" label detail);
       Fs_compat.save_file path (settings ());
       match save ~path at_fault with
       | Ok () -> failf "a save wrote %s" label
       | Error detail ->
         List.iter
           (fun key -> check bool (label ^ ": the refusal names " ^ key) true (contains detail key))
           named)
    [ ( "two key files that are not there"
      , settings ~key_file:(no_such_key ~path) ()
      , [ slot_c ]
      , [ "providers.claude_a.credentials"; "providers.claude_b.credentials" ] )
    ; ( "an address with a query"
      , settings ~endpoint:(api ^ "?region=x") ()
      , [ slot_a; slot_c ]
      , [ "providers.claude_b.endpoint" ] )
    ]
;;

(* [old] is declared, and no order, job or seat calls it. Its key file is gone
   and nobody says the window of its model. Neither costs anybody. *)
let test_an_account_nobody_calls_stops_nobody () =
  with_fixture @@ fun ~path ->
  let old = account "old" key_c ~speaks_as:"claude" ~key_file:(no_such_key ~path) in
  let text = runtime_toml () ^ old.tables ^ "\n[models.unused]\n\n[old.unused]\n" in
  (match load ~path text with
   | Ok _ -> ()
   | Error failure ->
     failf "a strict load refused it: %s"
       (Runtime_config_error.to_diagnostic_text ~config_path:path failure));
  start ~path "an account nobody calls" text;
  check (list (pair string bool)) "the server says which account" [ "old", false ]
    (List.map
       (fun ({ provider; called; fault = _ } : Runtime_account_admission.at_fault) ->
          provider.id, called)
       (Runtime.accounts_passed_over ()));
  check bool "and is not degraded for it" false
    Yojson.Safe.Util.(Runtime.startup_report_to_yojson () |> member "degraded" |> to_bool)
;;

(* The file on disk has the account turned off, or in no order, so its key costs
   nobody until a save calls it. *)
let test_a_save_that_first_calls_an_account_at_fault_is_refused () =
  with_fixture @@ fun ~path ->
  let without_its_key ?extra name key =
    account name key ~speaks_as:"claude" ~key_file:(no_such_key ~path) ?extra
  in
  let with_b extra = runtime_toml ~b:(without_its_key "claude_b" key_b ~extra) () in
  let c = without_its_key "claude_c" key_c in
  List.iter
    (fun (label, on_disk, calls_it, key) ->
       Fs_compat.save_file path on_disk;
       (match save ~path on_disk with
        | Ok () -> ()
        | Error detail -> failf "%s kept a save out: %s" label detail);
       match save ~path calls_it with
       | Ok () -> failf "a save called %s" label
       | Error detail -> check bool (label ^ ": the refusal names the key") true (contains detail key))
    [ ( "an account that is off"
      , with_b "enabled = false"
      , with_b ""
      , "providers.claude_b.credentials" )
    ; ( "an account in no order"
      , runtime_toml () ^ c.tables
      , runtime_toml ~others:[ c ] ()
      , "providers.claude_c.credentials" )
    ]
;;

(* An account and a model written a second time in other letters. The server that
   comes up calls both, as its file says, and a save adds no such name. *)
let test_names_that_differ_only_in_case () =
  with_fixture @@ fun ~path ->
  Masc_test_deps.with_process_env key_c (Some "synthetic-no-network-c") @@ fun () ->
  let model = "Claude-Haiku-5-5" in
  let capitals = account "CLAUDE_A" key_c ~speaks_as:"claude" in
  let respelled = { claude_b with step = step ~model ~service:"claude" "claude_b" } in
  let both =
    runtime_toml
      ~others:[ capitals ]
      ~lanes:[ lane_id, steps [ claude_a; capitals; claude_b; respelled ] ]
      ()
  in
  start ~path "names that differ only in case" both;
  check (list string) "the job calls every one of them"
    [ slot_a; runtime_id "CLAUDE_A"; slot_b; runtime_id ~model "claude_b" ]
    (selected_slots (Registry.current () |> require_ok "published registry") lane_id);
  (match save ~path (both ^ "\n[runtime.assignments]\nmoved = \"main\"\n") with
   | Ok () -> ()
   | Error detail -> failf "names the file has kept a save out: %s" detail);
  Fs_compat.save_file path (runtime_toml ());
  match save ~path both with
  | Ok () -> fail "a save wrote them"
  | Error detail ->
    List.iter
      (fun name -> check bool ("the refusal names " ^ name) true (contains detail name))
      [ "CLAUDE_A"; "claude_a"; model; haiku ]
;;

let refused_binding ~path text =
  match load ~path text with
  | Error (Runtime_config_error.Undeclared_bindings dropped) -> dropped
  | Error failure ->
    failf "refused for another reason: %s"
      (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
  | Ok _ -> fail "the configuration loaded"
;;

let test_a_catalog_provider_typo_is_refused_at_load () =
  with_fixture @@ fun ~path ->
  let text = runtime_toml ~a:(account "claude_a" key_a ~speaks_as:"claud") () in
  match refused_binding ~path text with
  | [ ( id
      , Runtime_config_error.Catalog_provider_refused
          { provider_id; catalog_provider; refusal = Runtime_adapter.Names_no_row } ) ] ->
    check string "the binding" slot_a id;
    check string "the account" "claude_a" provider_id;
    check string "the row it named" "claud" catalog_provider
  | dropped ->
    failf "unexpected refusal: %s"
      (String.concat "; "
         (List.map (fun (id, reason) -> id ^ ": " ^ Runtime_config_error.string_of_drop_reason reason) dropped))
;;

let test_a_catalog_row_that_names_another_row_is_refused () =
  with_fixture @@ fun ~path ->
  let text =
    runtime_toml ~others:[ account "claude" key_a ~speaks_as:"deepseek-anthropic" ] ()
  in
  match refused_binding ~path text with
  | [ ( "claude.claude-haiku-5-5"
      , Runtime_config_error.Catalog_provider_refused
          { provider_id = "claude"; refusal = Runtime_adapter.Beside_own_row; _ } ) ] -> ()
  | dropped ->
    failf "unexpected refusal: %s"
      (String.concat "; "
         (List.map (fun (id, reason) -> id ^ ": " ^ Runtime_config_error.string_of_drop_reason reason) dropped))
;;

let only_refusal ~path text =
  match refused_binding ~path text with
  | [ (id, Runtime_config_error.Catalog_provider_refused { refusal; _ }) ] -> id, refusal
  | dropped ->
    failf "unexpected refusal: %s"
      (String.concat "; "
         (List.map (fun (id, reason) -> id ^ ": " ^ Runtime_config_error.string_of_drop_reason reason) dropped))
;;

(* The catalog owns the dialect of the row the account speaks as. An operator
   who adds catalog-provider and leaves the old kind has made the same choice
   twice; the file is refused and names the key to remove, rather than the
   account being left out of every lane. *)
let test_kind_beside_catalog_provider_is_refused_at_load () =
  with_fixture @@ fun ~path ->
  let text =
    runtime_toml
      ~a:(account "claude_a" key_a ~speaks_as:"claude" ~extra:"kind = \"anthropic\"") ()
  in
  match only_refusal ~path text with
  | id, Runtime_adapter.Beside_kind -> check string "the binding" slot_a id
  | _, (Runtime_adapter.Names_no_row | Beside_own_row | Names_alias _) ->
    fail "a stated kind must be named as the cause"
;;

(* The catalog lookup reads any spelling of a row id, but an exact-output
   target matches the id as written. Without this refusal the account loads
   and its slot is left out of the lane at boot. *)
let test_another_spelling_of_the_row_is_refused_at_load () =
  with_fixture @@ fun ~path ->
  let text = runtime_toml ~a:(account "claude_a" key_a ~speaks_as:"Claude") () in
  match only_refusal ~path text with
  | id, Runtime_adapter.Names_alias row_id ->
    check string "the binding" slot_a id;
    check string "the row id to write" "claude" row_id
  | _, (Runtime_adapter.Names_no_row | Beside_own_row | Beside_kind) ->
    fail "another spelling of the row must be named as an alias"
;;

let test_an_official_client_may_not_name_a_catalog_row () =
  let text = {|[providers.cli]
protocol = "claude-code"
command = "claude"
catalog-provider = "claude"
|} in
  match Runtime_toml.parse_string text with
  | Ok _ -> fail "an official client naming a catalog row must not parse"
  | Error errors ->
    check bool "the error names the key" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) -> String.equal error.path "providers.cli.catalog-provider")
         errors)
;;

let init ~path text =
  Fs_compat.save_file path text;
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error detail -> failf "runtime initialization: %s" detail
;;

(* RFC §3.4: boot publishes without a slot the catalog cannot admit and keeps
   serving; the install check refuses the same file and says which slot. *)
let test_install_check_refuses_a_slot_boot_drops () =
  with_fixture @@ fun ~path ->
  let text =
    runtime_toml ~b:(manual "claude_b" key_b) ~models:(slots [ slot_a; slot_b ]) ()
  in
  init ~path text;
  (match Server_runtime_bootstrap.check_exact_output_registry () with
   | () -> fail "the install check passed a lane that boot would shorten"
   | exception Env_config_core.Config_error message ->
     let named = Printf.sprintf "lane %S slot 2 (%S) ignored because the binding it names resolved to no AGENT_CORE catalog row" lane_id slot_b in
     check bool ("names " ^ named) true (contains message named);
     check bool "says what to write" true (contains message Runtime_schema.catalog_provider_key);
     check bool "leaves the admitted account out" false (contains message (Printf.sprintf "(%S)" slot_a)));
  boot ~path text;
  let registry = Registry.current () |> require_ok "boot publishes without the slot" in
  check (list string) "boot keeps the admitted account" [ slot_a ] (selected_slots registry lane_id)
;;

let test_install_check_passes_when_every_slot_is_admitted () =
  with_fixture @@ fun ~path ->
  init ~path (runtime_toml ());
  Server_runtime_bootstrap.check_exact_output_registry ()
;;

(* RFC exact-lane-walks-one-slot-list Q5: a slot whose account the operator
   turned off is dropped, not refused. The install check passes the file and
   boot publishes the lane without that slot. *)
let test_install_check_passes_a_turned_off_slot () =
  with_fixture @@ fun ~path ->
  let text =
    runtime_toml ~b:(account "claude_b" key_b ~speaks_as:"claude" ~extra:"enabled = false") ()
  in
  init ~path text;
  Server_runtime_bootstrap.check_exact_output_registry ();
  boot ~path text;
  let registry = Registry.current () |> require_ok "boot publishes without the turned-off slot" in
  check (list string) "boot keeps the slot that is on" [ slot_a ] (selected_slots registry lane_id)
;;

(* #53032 review: the install check names each cause in the words boot logs,
   one sentence per slot joined by "; ". *)
let install_refusal ~path text =
  init ~path text;
  match Server_runtime_bootstrap.check_exact_output_registry () with
  | () -> fail "the install check passed a lane that boot would shorten"
  | exception Env_config_core.Config_error message -> message
;;

let names message sentence = check bool ("names " ^ sentence) true (contains message sentence)

let slot_in ?(lane = lane_id) position slot_id =
  Printf.sprintf "lane %S slot %d (%S)" lane position slot_id
;;

(* RFC exact-lane-walks-one-slot-list Q4: under the runtime bindings a slot
   that names no runtime would be admitted nowhere, so the file is refused at
   load, naming the lane key and the id, before boot or the install check
   reads it. *)
let test_a_slot_no_binding_carries_is_refused_at_load () =
  with_fixture @@ fun ~path ->
  let typo = slot_a ^ "-typo" and removed = runtime_id "claude_c" in
  Fs_compat.save_file path
    (runtime_toml ~lanes:[ lane_id, slots [ slot_a; typo; removed ] ] ());
  match Runtime.init_default ~config_path:path with
  | Ok () -> fail "a file naming a slot no binding carries loaded"
  | Error detail ->
    names detail (Printf.sprintf "[runtime.exact_output_lanes.%s].slots entry %S" lane_id typo)
;;

let official ?(extra = "") () =
  { tables =
      Printf.sprintf {|[providers.official]
protocol = "claude-code"
command = "fixture-not-executed"
max-concurrent = 1
%s

[runtime.services.claude-code.models.%s]
max-context = 200000
|} extra haiku
  ; step = step ~service:"claude-code" "official"
  }
;;

(* A lane's step that an official client answers is a CLI slot: the install
   check passes it and boot publishes it in its declared place, ahead of the
   HTTP slot written after it. *)
let test_install_check_passes_an_official_client_in_a_lane () =
  with_fixture @@ fun ~path ->
  let cli = runtime_id "official" in
  let client = official () in
  let text =
    runtime_toml ~others:[ client ] ~lanes:[ lane_id, steps [ client; claude_a ] ] ()
  in
  init ~path text;
  Server_runtime_bootstrap.check_exact_output_registry ();
  boot ~path text;
  let registry = Registry.current () |> require_ok "boot publishes the CLI slot" in
  check (list string) "the CLI slot keeps its declared place" [ cli; slot_a ]
    (selected_slots registry lane_id)
;;

(* Q5 for a CLI slot: an official client whose account says enabled = false
   loads, is dropped by boot, and passes the install check; the lane walks the
   slot that is on. *)
let test_install_check_passes_a_turned_off_official_client () =
  with_fixture @@ fun ~path ->
  let cli = runtime_id "official" in
  let client = official ~extra:"enabled = false" () in
  let text =
    runtime_toml ~others:[ client ] ~lanes:[ lane_id, steps [ client; claude_a ] ] ()
  in
  init ~path text;
  check (list string) "a turned-off official client is no CLI slot" []
    (Runtime.exact_output_cli_runtime_ids (Runtime.get_runtimes ()));
  Server_runtime_bootstrap.check_exact_output_registry ();
  boot ~path text;
  let registry = Registry.current () |> require_ok "boot publishes without the turned-off client" in
  check (list string) "boot keeps the slot that is on" [ slot_a ] (selected_slots registry lane_id);
  check (list string) "and drops the turned-off client" [ cli ]
    (List.filter_map
       (fun (slot : Registry.rejected_slot) ->
          if String.equal slot.lane_id lane_id then Some slot.slot_id else None)
       (Registry.rejected_slots registry))
;;

let test_install_check_names_a_model_the_catalog_has_no_row_for () =
  with_fixture @@ fun ~path ->
  let model = "claude-mystery-9" in
  let mystery = runtime_id ~model "claude_a" in
  let calling_it =
    { tables =
        Printf.sprintf
          "[runtime.services.claude.models.%s]\nmax-context = 200000\ntools-support = false\n"
          model
    ; step = step ~model ~service:"claude" "claude_a"
    }
  in
  let message =
    install_refusal ~path
      (runtime_toml ~others:[ calling_it ] ~lanes:[ lane_id, slots [ slot_a; mystery ] ] ())
  in
  names
    message
    (slot_in 2 mystery
     ^ Printf.sprintf
         " ignored because model %S has no AGENT_CORE catalog row under provider %S and \
          runtime.toml model %S states no "
         model
         "claude_a"
         model)
;;

(* A slot rule 3 leaves out is named with the sentence the boot WARN logs for
   it. The deployment preflight refuses rule-3 gaps before this check, so
   this reaches the check directly. *)
let test_install_check_names_a_deadline_gap_as_boot_does () =
  with_fixture @@ fun ~path ->
  let b = account "claude_b" key_b ~speaks_as:"claude" in
  let b =
    { b with
      tables =
        Str.global_replace (Str.regexp_string "exact-body-timeout-s = 1200.0\n") "" b.tables
    }
  in
  let message = install_refusal ~path (runtime_toml ~b ()) in
  let gaps =
    List.filter
      (fun (gap : Runtime_config_error.exact_slot_body_deadline_gap) ->
         String.equal (Runtime_schema.exact_lane_key gap.owner) lane_id)
      (Runtime.exact_slot_body_deadline_gaps ())
  in
  check int "one gap in the lane" 1 (List.length gaps);
  List.iter
    (fun gap ->
       names
         message
         ("slot left out until its provider declares a whole-request deadline: "
          ^ Runtime_config_error.exact_slot_body_deadline_gap_to_string gap))
    gaps
;;

let () =
  run "account provider catalog row"
    [ ( "exact"
      , [ test_case "accounts of a catalog row are exact slots" `Quick
            test_accounts_of_a_catalog_row_are_exact_slots
        ; test_case "accounts without the key are not exact slots" `Quick
            test_accounts_without_the_key_are_not_exact_slots
        ] )
    ; ( "accounts"
      , [ test_case "two accounts of one row admit apart" `Quick
            test_two_accounts_of_one_row_admit_apart
        ; test_case "a spent account leaves the other open" `Quick
            test_a_spent_account_leaves_the_other_open
        ; test_case "an account at fault costs only itself" `Quick
            test_an_account_at_fault_costs_only_itself
        ; test_case "an account nobody calls stops nobody" `Quick
            test_an_account_nobody_calls_stops_nobody
        ; test_case "names that differ only in case" `Quick test_names_that_differ_only_in_case
        ; test_case "a save that first calls an account at fault is refused" `Quick
            test_a_save_that_first_calls_an_account_at_fault_is_refused
        ] )
    ; ( "install check"
      , [ test_case "refuses a slot boot drops" `Quick test_install_check_refuses_a_slot_boot_drops
        ; test_case "passes when every slot is admitted" `Quick
            test_install_check_passes_when_every_slot_is_admitted
        ; test_case "a slot no binding carries is refused at load" `Quick
            test_a_slot_no_binding_carries_is_refused_at_load
        ; test_case "passes a turned-off slot" `Quick test_install_check_passes_a_turned_off_slot
        ; test_case "passes an official client in a lane" `Quick
            test_install_check_passes_an_official_client_in_a_lane
        ; test_case "passes a turned-off official client" `Quick
            test_install_check_passes_a_turned_off_official_client
        ; test_case "names a model the catalog has no row for" `Quick
            test_install_check_names_a_model_the_catalog_has_no_row_for
        ; test_case "names a deadline gap as boot does" `Quick
            test_install_check_names_a_deadline_gap_as_boot_does
        ] )
    ; ( "refusals"
      , [ test_case "a catalog-provider typo is refused at load" `Quick
            test_a_catalog_provider_typo_is_refused_at_load
        ; test_case "a catalog row that names another row is refused" `Quick
            test_a_catalog_row_that_names_another_row_is_refused
        ; test_case "kind beside catalog-provider is refused at load" `Quick
            test_kind_beside_catalog_provider_is_refused_at_load
        ; test_case "another spelling of the row is refused at load" `Quick
            test_another_spelling_of_the_row_is_refused_at_load
        ; test_case "an official client may not name a catalog row" `Quick
            test_an_official_client_may_not_name_a_catalog_row
        ] )
    ]
;;
