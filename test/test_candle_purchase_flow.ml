(* Test funding is a complete historical payout, not an orphan mint. *)
let funding_rows (at : Candle_time.t) (payment : Candle_payment.t) : Candle_event.t list =
  let identity = payment.identity in
  let keeper = match payment.allocations with
    | [allocation] -> allocation.Candle_payment.keeper
    | _ -> Alcotest.fail "funding fixture expects one Keeper" in
  let task_ids = List.map (fun (r : Candle_appraisal.task_relation) -> r.task_id) payment.relations in
  [ {Candle_event.at;body=Candle_event.Half_life_set Candle_decay.Off}
  ; {Candle_event.at;body=Candle_event.Snapshot
      {goal_id=identity.goal_id;request_id=identity.request_id;
       verification_run_id=identity.verification_run_id;criterion_revision="funding-proof";
       passed_at=at;goal_created_at=(match Candle_time.of_rfc3339 "1970-01-01T00:00:00Z" with
         | Ok value -> value | Error detail -> Alcotest.fail detail);
       due_date=None;title="Completed funding fixture";measure=Goal_measure_fixture.done_when "1";
       procedure="completed";linked_task_ids=task_ids}}
  ; {Candle_event.at;body=Candle_event.Payout_owed
      {goal_id=identity.goal_id;request_id=identity.request_id;
       verification_run_id=identity.verification_run_id;passed_at=at;confirmed_at=at}}
  ; {Candle_event.at;body=Candle_event.Candidates
      {goal_id=identity.goal_id;request_id=identity.request_id;
       verification_run_id=identity.verification_run_id;
       tasks=List.map (fun id -> id, Candle_event.Found
         {title="Completed contribution";assignee=Some keeper;
          status=Candle_event.Done {completed_at=(match Candle_time.of_rfc3339 "2026-09-20T00:00:00Z" with
            | Ok value -> value | Error detail -> Alcotest.fail detail)}}) task_ids;
       candidate_task_ids=task_ids;candidate_keepers=[keeper];
       candidate_task_keepers=List.map (fun id -> id, Some keeper) task_ids}}
  ; {Candle_event.at;body=Candle_event.Paid payment}
  ]
;;

(* Real Keeper/MCP tools read and mutate the authoritative ledger. Values in
   this file are explicit scenario prices, not product economic defaults. *)
open Alcotest
open Masc
module E = Candle_event
module Item = Keeper_portrait_item
module U = Yojson.Safe.Util

let () = Mirage_crypto_rng_unix.use_default ()

let ok = function
  | Ok value -> value
  | Error detail -> fail detail
;;

let at = ok (Candle_time.of_rfc3339 "2026-09-29T10:00:00Z")

let payout_config =
  {|[payout]
weight_max = 10
deduction_rate = 0
deduction_floor = 1000
share_rounding = "largest_remainder"
remainder_tie_break = "name_ascending"
deduction_rounding = "down"
[payout.grade_criteria]
trivial = "Minor adjustment"
small = "Bounded change"
medium = "Connected feature"
large = "Cross-feature work"
epic = "System outcome"
[payout.grades_milli]
trivial = 1000
small = 2000
medium = 3000
large = 4000
epic = 5000
|}
;;

let write_config_half_life config ~half_life shop =
  let path =
    Config_dir_resolver.candle_toml_path_for_base_path
      ~base_path:config.Workspace.base_path
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path ("half_life = " ^ half_life ^ "\n" ^ payout_config ^ shop)
;;

let write_config config shop = write_config_half_life config ~half_life:"\"off\"" shop
;;

let with_workspace f =
  let base_path = Filename.temp_dir "candle-purchase-flow-" "" in
  Fun.protect
    ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path)
    (fun () ->
       Masc_test_deps.with_process_env Env_config_core.base_path_env_key (Some base_path)
       @@ fun () ->
       (* Fresh test executables strip inherited config-directory overrides.
          Both processes must read the policy written under the explicit
          workspace base, not depend on the parent's post-startup override. *)
       Masc_test_deps.with_process_env
         Env_config_core.config_dir_env_key
         None
       @@ fun () ->
       Eio_main.run
       @@ fun env ->
       Eio.Switch.run
       @@ fun sw ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Eio.Switch.on_release sw Fs_compat.clear_fs;
       Masc_test_deps.init_eio_clock ~sw env;
       Eio_context.with_test_env
         ~sw
         ~net:(Eio.Stdenv.net env)
         ~clock:(Eio.Stdenv.clock env)
         ~mono_clock:(Eio.Stdenv.mono_clock env)
       @@ fun () ->
       Candle_status.install_appraiser_check (fun () -> Ok ());
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
       write_config
         config
         "\n[shop.prices_milli]\nglasses = 400\nmedal = 700\ncrown = 700\n";
       f env sw config)
;;

let meta name =
  ok
    (Masc_test_deps.meta_of_json_fixture
       (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ]))
;;

let call config name tool args =
  Keeper_tool_in_process_runtime.handle_masc_misc_with_outcome
    ~source_context:None
    ~config
    ~meta:(meta name)
    ~name:tool
    ~args
;;

let succeeded (result : Keeper_tool_execution.t) =
  match result.disposition, result.data with
  | Tool_result.Completed (), Some data -> data
  | _ -> failf "tool did not complete: %s" result.raw_output
;;

let rejected code (result : Keeper_tool_execution.t) =
  match result.disposition, result.data with
  | Tool_result.Failed _, Some data ->
    check string "typed refusal code" code U.(member "error_code" data |> to_string)
  | _ -> failf "expected refusal %s: %s" code result.raw_output
;;

let balance config keeper =
  call config keeper "keeper_candle_balance" (`Assoc []) |> succeeded
;;

let buy config keeper item =
  call config keeper "keeper_candle_purchase" (`Assoc [ "item", `String item ])
;;

let ledger_path config = Candle_ledger.path ~base_path:config.Workspace.base_path
let bytes config = In_channel.with_open_bin (ledger_path config) In_channel.input_all

let events config =
  match Candle_ledger.read ~base_path:config.Workspace.base_path with
  | Ok view -> Candle_ledger.events view
  | Error error -> fail (Candle_ledger.read_error_to_string error)
;;

let append config rows =
  match
    Candle_ledger.update ~base_path:config.Workspace.base_path (fun _ -> Ok (rows, ()))
  with
  | Ok () -> ()
  | Error error -> fail (Candle_ledger.update_error_to_string Fun.id error)
;;

let payment_fixture ?(run = "confirmed-verifier") ~goal ~keeper amount =
    ok
      (Candle_payment.make ~distribution:{Candle_math.share_rounding=Candle_math.Largest_remainder;tie_break=Candle_math.Name_ascending;deduction_rounding=Candle_math.Floor}
         ~identity:
           { goal_id = goal
           ; request_id = "confirmed-request"
           ; verification_run_id = run
           }
         ~grade:(Option.get (Candle_grade.of_string "trivial"))
         ~total_milli:amount
         ~grade_trace:{ run_id = "grade"; slot_id = "grade-slot" }
         ~relations:
           [ { task_id = "task"
             ; relation = Candle_appraisal.Related
             ; trace = { run_id = "relation"; slot_id = "relation-slot" }
             }
           ]
         ~weights_trace:{ run_id = "weights"; slot_id = "weights-slot" }
         ~weight_max:1
         ~deduction_rate:0
         ~deduction_floor:1000
         ~overdue_hours:0
         ~weights:[ keeper, 1 ])

;;

let credit config ~goal ~keeper amount =
  append config (funding_rows at (payment_fixture ~goal ~keeper amount))
;;

let purchases config =
  events config
  |> List.filter_map (fun (event : E.t) ->
    match event.body with
    | E.Purchased p -> Some (p.keeper, Item.id p.item, p.amount_milli)
    | E.Half_life_set _ | E.Equipped _ -> None
    | E.Snapshot _
    | E.Payout_owed _
    | E.Candidates _ | E.Candidates_fenced _
    | E.Candidate_window_held _ | E.Candidate_window_released _
    | E.Unattributed _
    | E.Paid _
    | E.Granted _ | E.Gifted _ | E.Gifted_item _
    | E.Payout_failed _ -> None)
;;

let replay_in_fresh_process config keeper =
  Eio_unix.run_in_systhread (fun () ->
    let channel =
      Unix.open_process_args_in
        Sys.executable_name
        [| Sys.executable_name
         ; "--replay-candle-account"
         ; config.Workspace.base_path
         ; keeper
        |]
    in
    let output = In_channel.input_all channel in
    match Unix.close_process_in channel with
    | Unix.WEXITED 0 -> Yojson.Safe.from_string output
    | _ -> failf "fresh process could not replay the account: %s" output)
;;

let test_appraiser_outage_preserves_wallet_and_equipment () =
  with_workspace (fun _ _ config ->
    credit config ~goal:"appraiser-outage-funding" ~keeper:"keeper-a" 1000;
    let base_path = config.Workspace.base_path in
    Candle_status.install_appraiser_check (fun () -> Error "fixture appraiser unavailable");
    Fun.protect
      ~finally:(fun () -> Candle_status.install_appraiser_check (fun () -> Ok ()))
      (fun () ->
        check string "earned money remains visible" "1000"
          U.(member "balance_milli" (balance config "keeper-a") |> to_string);
        let catalog = call config "keeper-a" "keeper_candle_catalog" (`Assoc []) |> succeeded in
        check bool "the configured shop stays available" true
          (List.exists (fun row -> U.(member "id" row = `String "glasses"))
             U.(member "items" catalog |> to_list));
        let purchase = buy config "keeper-a" "glasses" |> succeeded in
        check string "spending retains the canonical debit" "600"
          U.(member "account" purchase |> member "balance_milli" |> to_string);
        let equipped = call config "keeper-a" "keeper_candle_equip"
            (`Assoc ["slot",`String "face";"item",`String "glasses"]) |> succeeded in
        check bool "owned equipment can be worn" true
          U.(member "changed" equipped |> to_bool);
        let now () = Time_compat.now () in
        let observed = Candle_equipment.reader ~now ~base_path () ~keeper:"keeper-a" in
        let persisted = Candle_equipment.read_persisted ~now ~base_path ~keeper:"keeper-a" in
        check bool "roster and persisted portraits retain the same equipment" true
          (match observed, persisted with Ok left, Ok right -> left = right | _ -> false);
        (match Candle_status.for_appraisal ~base_path with
         | Candle_config.Disabled {reason} ->
           check string "new earning still needs an appraiser" "fixture appraiser unavailable" reason
         | Candle_config.Off | Candle_config.Enabled _ -> fail "appraisal bypassed its unavailable lane");
        let committed = bytes config in
        let policy_path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path in
        Sys.remove policy_path;
        rejected "candle_off" (call config "keeper-a" "keeper_candle_balance" (`Assoc []));
        rejected "candle_off" (buy config "keeper-a" "medal");
        rejected "equipment_unavailable"
          (call config "keeper-a" "keeper_candle_equip"
             (`Assoc ["slot",`String "face";"item",`String "default"]));
        Fs_compat.save_file policy_path "half_life_hours = 72\n";
        rejected "candle_disabled" (call config "keeper-a" "keeper_candle_catalog" (`Assoc []));
        check string "disabled money operations preserve every durable fact" committed (bytes config)))
;;

let test_tool_purchase_and_restart () =
  with_workspace (fun _ _ config ->
    credit config ~goal:"goal-a" ~keeper:"keeper-a" 1000;
    credit config ~goal:"goal-b" ~keeper:"keeper-b" 500;
    let before = balance config "keeper-a" in
    check
      int
      "actual Keeper owns its credit"
      1000
      U.(member "balance_milli" before |> to_string |> int_of_string);
    check
      string
      "the Keeper turn selects its wallet"
      "keeper-a"
      U.(member "keeper" before |> to_string);
    let receipt = buy config "keeper-a" "glasses" |> succeeded in
    check int "configured price was paid" 400 U.(member "amount_milli" receipt |> to_string |> int_of_string);
    check
      int
      "atomic receipt includes the remaining balance"
      600
      U.(member "account" receipt |> member "balance_milli" |> to_string |> int_of_string);
    check
      (list string)
      "purchase owns the canonical item"
      [ "glasses" ]
      U.(
        member "account" receipt |> member "owned_items" |> to_list |> List.map to_string);
    check
      int
      "another Keeper's wallet is untouched"
      500
      U.(member "balance_milli" (balance config "keeper-b") |> to_string |> int_of_string);
    rejected "already_owned" (buy config "keeper-a" "glasses");
    let committed = bytes config in
    rejected
      "invalid_arguments"
      (call
         config
         "keeper-a"
         "keeper_candle_purchase"
         (`Assoc [ "item", `String "medal"; "keeper", `String "keeper-b" ]));
    check string "a target argument changes no account" committed (bytes config);
    write_config config "\n[shop.prices_milli]\nglasses = 900\n";
    let replayed = replay_in_fresh_process config "keeper-a" in
    check
      int
      "fresh process replays the stored debit, not today's price"
      600
      U.(member "balance_milli" replayed |> to_string |> int_of_string);
    check
      (list string)
      "fresh process restores ownership"
      [ "glasses" ]
      U.(member "owned_items" replayed |> to_list |> List.map to_string);
    check int "repeated purchase appended no duplicate" 1 (List.length (purchases config)))
;;

let concurrent_buy config ~initial ~first ~second ~remaining ~retry_code =
  credit config ~goal:"concurrent-goal" ~keeper:"keeper-a" initial;
  let start, release = Eio.Promise.create () in
  let results =
    Eio.Fiber.pair
      (fun () ->
         Eio.Promise.resolve release ();
         buy config "keeper-a" first)
      (fun () ->
         Eio.Promise.await start;
         buy config "keeper-a" second)
  in
  let successful (r : Keeper_tool_execution.t) =
    match r.disposition with
    | Tool_result.Completed () -> true
    | Tool_result.Failed _ | Tool_result.Deferred () -> false
  in
  let left, right = results in
  check
    int
    "only one concurrent purchase committed"
    1
    (List.length (List.filter successful [ left; right ]));
  check int "ledger has exactly one debit" 1 (List.length (purchases config));
  let account = balance config "keeper-a" in
  check
    int
    "concurrent requests cannot overspend"
    remaining
    U.(member "balance_milli" account |> to_string |> int_of_string);
  check
    int
    "only the committed item became owned"
    1
    U.(member "owned_items" account |> to_list |> List.length);
  let failed_item = if successful left then second else first in
  rejected retry_code (buy config "keeper-a" failed_item)
;;

let test_concurrent_distinct_purchases () =
  with_workspace (fun _ _ config ->
    concurrent_buy
      config
      ~initial:1000
      ~first:"medal"
      ~second:"crown"
      ~remaining:300
      ~retry_code:"insufficient_balance")
;;

let test_concurrent_same_purchase () =
  with_workspace (fun _ _ config ->
    concurrent_buy
      config
      ~initial:2000
      ~first:"medal"
      ~second:"medal"
      ~remaining:1300
      ~retry_code:"already_owned")
;;

let test_explicit_prices_and_unpriced_items () =
  with_workspace (fun _ _ config ->
    credit config ~goal:"price-goal" ~keeper:"keeper-a" 1000;
    write_config config "";
    let catalog =
      call config "keeper-a" "keeper_candle_catalog" (`Assoc []) |> succeeded
    in
    let items = U.(member "items" catalog |> to_list) in
    check
      int
      "catalog is exactly the renderer's canonical catalog"
      (List.length Item.all)
      (List.length items);
    check
      bool
      "no price is invented"
      true
      (List.for_all (fun row -> U.member "price_status" row = `String "unpriced") items);
    let original = bytes config in
    rejected "unpriced_item" (buy config "keeper-a" "glasses");
    List.iter
      (fun shop ->
         write_config config shop;
         rejected "candle_disabled" (buy config "keeper-a" "glasses");
         check string "invalid policy cannot mutate the ledger" original (bytes config))
      [ "\n[shop.prices_milli]\nglasses = -1\n"
      ; "\n[shop.prices_milli]\nglasses = 1.5\n"
      ; "\n[shop.prices_milli]\nunknown_item = 100\n"
      ; "\n[shop.prices_milli]\nbare_face = 100\n"
      ; "\n[shop.slot_prices_milli]\nunknown_slot = 400\n"
      ; "\n[shop.slot_prices_milli]\nface = -1\n"
      ];
    (* An empty [shop] table carries no price and breaks no rule: the policy
       stays enabled and the purchase is refused as unpriced, not disabled. *)
    write_config config "\n[shop]\n";
    rejected "unpriced_item" (buy config "keeper-a" "glasses");
    check string "an empty shop table cannot mutate the ledger" original (bytes config);
    write_config config "\n[shop.prices_milli]\nglasses = 0\n";
    ignore (buy config "keeper-a" "glasses" |> succeeded);
    check
      int
      "an explicit zero price grants ownership without minting money"
      1000
      U.(member "balance_milli" (balance config "keeper-a") |> to_string |> int_of_string);
    rejected "already_owned" (buy config "keeper-a" "glasses"))
;;

let test_slot_price_and_wear () =
  with_workspace (fun _ _ config ->
    let keeper = "keeper-a" in
    credit config ~goal:"wardrobe" ~keeper 900;
    write_config config "\n[shop.slot_prices_milli]\nface = 300\n[shop.prices_milli]\nglasses = 0\n";
    let checkout item equip price =
      call config keeper "keeper_candle_purchase"
        (`Assoc ["item", `String item; "equip", equip; "expected_price_milli", `Int price]) in
    let before = bytes config in
    rejected "price_changed" (checkout "monocle" (`Bool true) 299);
    rejected "invalid_arguments" (checkout "monocle" (`String "true") 300);
    rejected "unpriced_item" (checkout "medal" (`Bool true) 300);
    check string "refused checkout keeps the ledger intact" before (bytes config);
    let receipt = succeeded (checkout "monocle" (`Bool true) 300) in
    check string "slot price debited once" "600"
      U.(member "account" receipt |> member "balance_milli" |> to_string);
    check bool "receipt confirms the selection" true U.(member "equipped" receipt |> to_bool);
    let glasses = succeeded (checkout "glasses" (`Bool false) 0) in
    check string "free item overrides face price" "0" U.(member "amount_milli" glasses |> to_string);
    let committed = bytes config in
    rejected "already_owned" (checkout "monocle" (`Bool true) 300);
    check string "a retried purchase has no effect" committed (bytes config);
    let stored = match Candle_balance.replay (events config) with
      | Ok state -> state | Error reason -> fail (Candle_balance.error_to_string reason) in
    let monocle = Option.get (Item.of_id "monocle") in
    check bool "the purchased selection survives replay and a later inventory-only buy" true
      (Candle_balance.selection stored ~keeper ~slot:Item.Face = E.Item monocle))
;;

let test_large_tool_amounts_remain_exact () =
  with_workspace (fun _ _ config ->
    let amount = 9_007_199_254_740_993 in
    (* Each payout stays within Candle_math's checked multiplication range;
       their combined wallet crosses JavaScript's safe-integer boundary. *)
    credit config ~goal:"large-wallet-a" ~keeper:"keeper-a" 4_503_599_627_370_497;
    credit config ~goal:"large-wallet-b" ~keeper:"keeper-a" 4_503_599_627_370_496;
    write_config config
      ("\n[shop.prices_milli]\nglasses = " ^ string_of_int amount ^ "\n");
    let account = balance config "keeper-a" in
    check string "large wallet is a decimal string" (string_of_int amount)
      U.(member "balance_milli" account |> to_string);
    let catalog =
      call config "keeper-a" "keeper_candle_catalog" (`Assoc []) |> succeeded in
    let glasses = U.(member "items" catalog |> to_list)
      |> List.find (fun row -> U.(member "id" row |> to_string) = "glasses") in
    check string "large price is a decimal string" (string_of_int amount)
      U.(member "price_milli" glasses |> to_string);
    let receipt = buy config "keeper-a" "glasses" |> succeeded in
    check string "large debit is a decimal string" (string_of_int amount)
      U.(member "amount_milli" receipt |> to_string);
    check string "remaining balance is exact zero" "0"
      U.(member "account" receipt |> member "balance_milli" |> to_string))
;;

let test_corruption_and_partial_tail_are_read_only () =
  with_workspace (fun _ _ config ->
    credit config ~goal:"corruption-goal" ~keeper:"keeper-a" 1000;
    let valid = bytes config in
    let invalid_purchase =
      `Assoc
        [ "kind", `String "purchased"
        ; "at", Candle_time.to_yojson at
        ; "keeper", `String "keeper-a"
        ; "item", `String "glasses"
        ; "amount_milli", `Int 2000
        ]
    in
    List.iter
      (fun (suffix, expected) ->
         let original = valid ^ suffix in
         Fs_compat.save_file (ledger_path config) original;
         rejected expected (call config "keeper-a" "keeper_candle_balance" (`Assoc []));
         rejected expected (buy config "keeper-a" "glasses");
         ignore (call config "keeper-a" "keeper_candle_catalog" (`Assoc []) |> succeeded);
         check
           string
           "read/catalog/purchase never repair a damaged ledger"
           original
           (bytes config))
      [ "{\"kind\":\"purchased\"", "ledger_unavailable"
      ; "{\"kind\":\"unknown\"}\n", "ledger_unavailable"
      ; Yojson.Safe.to_string invalid_purchase ^ "\n", "account_invalid"
      ])
;;

let test_settlement_replay_requires_durable_authority () =
  let payment = payment_fixture ~goal:"forged-goal" ~keeper:"keeper-a" 1000 in
  let outsider = payment_fixture ~goal:"forged-goal" ~keeper:"outsider" 1000 in
  let paid p : E.t = {E.at;body=E.Paid p} in
  let snapshot, owed, candidates = match funding_rows at payment with
    | [_policy;snapshot;owed;candidates;_] -> snapshot,owed,candidates
    | _ -> fail "invalid complete payout fixture" in
  let wrong_run = payment_fixture ~run:"another-run" ~goal:"forged-goal" ~keeper:"keeper-a" 1000 in
  let candidate_status status = match candidates.body with
    | E.Candidates c -> {candidates with body=E.Candidates
        {c with tasks=List.map (fun (id,lookup) -> id,match lookup with
          | E.Found task -> E.Found {task with status}
          | E.Deleted -> E.Deleted
          | E.Found_uncertain task -> E.Found_uncertain task
          | E.Unobserved -> E.Unobserved) c.tasks}}
    | _ -> fail "expected Candidates" in
  (* A candidate id that no observed Snapshot-linked task backs. *)
  let ghost_candidate = match candidates.body with
    | E.Candidates c -> {candidates with body=E.Candidates
        {c with candidate_task_ids = "ghost-task" :: c.candidate_task_ids}}
    | _ -> fail "expected Candidates" in
  let unlinked = match snapshot.body with
    | E.Snapshot s -> {snapshot with body=E.Snapshot {s with linked_task_ids=[]}}
    | _ -> fail "expected Snapshot" in
  let with_healthy_ledger f =
    with_workspace (fun _ _ config ->
      credit config ~goal:"healthy-goal" ~keeper:"keeper-a" 1000;
      f config (bytes config)) in
  let refuses_append (config : Workspace.config) healthy suffix =
    (* A writer cannot persist an arithmetic-valid settlement without its
       authority, or under a candidate list today's window would not make.
       The whole proposed batch must remain unwritten. *)
    (match Candle_ledger.update ~base_path:config.base_path (fun _ -> Ok (suffix, ())) with
     | Error (Candle_ledger.Event_unwritable _) -> ()
     | _ -> fail "invalid settlement reached the append boundary");
    check string "refused append preserved every ledger byte" healthy (bytes config) in
  let stored_text healthy suffix =
    healthy ^ String.concat "" (List.map (fun event -> ok (E.to_line event) ^ "\n") suffix) in
  (* A settlement without its authority is not a ledger anyone can pay or buy
     from, however it got into the file. *)
  List.iter (fun suffix ->
    with_healthy_ledger (fun config healthy ->
      refuses_append config healthy suffix;
      let damaged = stored_text healthy suffix in
      Fs_compat.save_file (ledger_path config) damaged;
      rejected "ledger_unavailable" (call config "keeper-a" "keeper_candle_balance" (`Assoc []));
      rejected "ledger_unavailable" (buy config "keeper-a" "glasses");
      check string "read and purchase do not rewrite invalid authority" damaged (bytes config);
      Fs_compat.save_file (ledger_path config) healthy;
      ignore (buy config "keeper-a" "glasses" |> succeeded);
      check string "valid historical funding still buys the configured item" "600"
        U.(member "balance_milli" (balance config "keeper-a") |> to_string)))
    [ [paid payment]
    ; [snapshot;owed;paid payment]
    ; [snapshot;owed;candidates;paid outsider]
    ; [snapshot;owed;candidates;paid wrong_run]
    ; [snapshot;owed;candidates;paid payment;paid payment]
    ; [unlinked;owed;candidates;paid payment]
    ; [snapshot;owed;ghost_candidate;paid payment]
    ];
  (* The candidate list of a stored Candidates row was decided under the window
     of its time. A new settlement is held to today's window, but a stored one
     is read back against the recorded list, so it neither blocks the ledger nor
     disappears from the balance. *)
  List.iter (fun suffix ->
    with_healthy_ledger (fun config healthy ->
      refuses_append config healthy suffix;
      let stored = stored_text healthy suffix in
      Fs_compat.save_file (ledger_path config) stored;
      check string "the recorded candidate list is credited on read, on top of the healthy 1000" "2000"
        U.(member "balance_milli" (balance config "keeper-a") |> to_string);
      check string "reading does not rewrite the stored settlement" stored (bytes config)))
    [ [snapshot;owed;candidate_status E.Todo;paid payment]
    ; [snapshot;owed;candidate_status (E.Done {completed_at=ok (Candle_time.of_rfc3339 "1970-01-01T00:00:00Z")});paid payment]
    ; [snapshot;owed;candidate_status (E.Done {completed_at=ok (Candle_time.of_rfc3339 "2026-09-30T00:00:00Z")});paid payment]
    ]
;;

let test_keeper_dispatch_and_mcp_use_trusted_self () =
  with_workspace (fun env sw config ->
    credit config ~goal:"identity-a" ~keeper:"keeper-a" 1000;
    credit config ~goal:"identity-b" ~keeper:"keeper-b" 500;
    let fallback =
      match
        Keeper_tag_dispatch.dispatch
          ~config
          ~keeper_name:"keeper-a"
          ~agent_name:"keeper-b"
          ~tag:Tool_dispatch.Mod_misc
          ~name:"keeper_candle_balance"
          ~args:(`Assoc [])
      with
      | Some result -> result
      | None -> fail "Keeper tag route omitted Candle"
    in
    check bool "Keeper tag route succeeds" true (Tool_result.is_success fallback);
    check
      string
      "stable Keeper overrides its task actor"
      "keeper-a"
      U.(member "keeper" (Tool_result.data fallback) |> to_string);
    let stored_meta = meta "keeper-a" in
    let meta_path = Keeper_types_profile.keeper_meta_path config "keeper-a" in
    Fs_compat.mkdir_p (Filename.dirname meta_path);
    Fs_compat.save_file
      meta_path
      (Yojson.Safe.to_string (Keeper_meta_json.meta_to_json stored_meta));
    let token =
      match
        Auth.create_token config.base_path ~agent_name:"keeper-a" ~role:Masc_domain.Worker
      with
      | Ok (token, _) -> token
      | Error error -> fail (Masc_domain.masc_error_to_string error)
    in
    let state = Mcp_server_eio.For_testing.create_state ~base_path:config.base_path () in
    let mcp ?auth_token args =
      Mcp_server_eio.execute_tool_eio
        ~sw
        ~clock:(Eio.Stdenv.clock env)
        ~workspace_scope:(Mcp_server.workspace_scope state)
        ~bearer:(Masc_test_deps.door_bearer ~base_path:config.base_path auth_token)
        state
        ~name:"keeper_candle_balance"
        ~arguments:args
    in
    let own = mcp ~auth_token:token (`Assoc []) in
    check
      bool
      ("authenticated Keeper reaches Candle: " ^ Tool_result.message own)
      true
      (Tool_result.is_success own);
    check
      string
      "bearer owner selects its wallet"
      "keeper-a"
      U.(member "keeper" (Tool_result.data own) |> to_string);
    let spoof = mcp (`Assoc [ "_agent_name", `String "keeper-a" ]) in
    check
      bool
      "a self-declared name cannot select a wallet"
      false
      (Tool_result.is_success spoof);
    let other = mcp ~auth_token:token (`Assoc [ "keeper", `String "keeper-b" ]) in
    check
      bool
      "wallet targets are not accepted arguments"
      false
      (Tool_result.is_success other);
    check
      int
      "identity probes did not debit either wallet"
      0
      (List.length (purchases config)))
;;

let test_policy_intervals_preserve_purchase_and_equipped_ownership () =
  with_workspace (fun _ _ config ->
    credit config ~goal:"decay-goal" ~keeper:"keeper-a" 1000;
    let keeper = ok (Keeper_id.Keeper_name.of_string "keeper-a") in
    let base_path = config.Workspace.base_path in
    let start = Ptime.to_float_s (Candle_time.to_ptime at) in
    let clock = ref start in
    let now () = !clock in
    let account () = match Candle_shop.account ~now ~base_path ~keeper with
      | Ok account -> account
      | Error error -> fail (Candle_shop.error_to_string error) in
    let shop = "\n[shop.prices_milli]\nglasses = 400\n" in
    write_config_half_life config ~half_life:"2" shop;
    let before_read = bytes config in
    check int "old Off interval preserves the original funding" 1000 (account ()).balance_milli;
    check string "a balance read does not publish the requested decay policy" before_read (bytes config);
    clock := start +. 3600.;
    check int "displaying a balance does not start decay" 1000 (account ()).balance_milli;
    check string "an intermediate display creates no monetary rounding event" before_read (bytes config);
    clock := start +. 7200.;
    let item = match Item.of_id "glasses" with Some item -> item | None -> fail "missing canonical glasses" in
    let receipt = match Candle_shop.purchase ~now ~base_path ~keeper ~item with
      | Ok receipt -> receipt
      | Error error -> fail (Candle_shop.error_to_string error) in
    check int "purchase starts the new policy at its own instant" 600 receipt.account.balance_milli;
    check bool "the purchased item is owned" true (List.mem item receipt.account.owned_items);
    clock := start +. 10800.;
    (match Candle_equipment.equip ~now ~base_path ~keeper ~slot:(Item.slot item) ~choice:(E.Item item) with
     | Ok receipt -> check bool "owned item changes equipment" true receipt.changed
     | Error error -> fail (Candle_equipment.error_to_string error));
    clock := start +. 14400.;
    check int "equipment did not split the monetary interval" 300 (account ()).balance_milli;
    let observation = Candle_observe.read ~now ~base_path in
    check (option string) "one response uses the same current wallet" (Some "300")
      (Candle_observe.balance observation ~keeper:"keeper-a");
    (match Candle_observe.equipment observation ~keeper:"keeper-a" with
     | Ok equipment -> check bool "portrait retains the purchased equipment" true
         (equipment = Keeper_portrait_item.preview item (Keeper_portrait_look.equipment_of_name "keeper-a"))
     | Error detail -> fail detail);
    let before_portrait = bytes config in
    let early () = start -. 60. in
    (match Candle_equipment.read_persisted ~now:early ~base_path ~keeper:"keeper-a" with
     | Ok equipment -> check bool "rollback preserves recorded equipment" true
         (equipment = Item.preview item (Keeper_portrait_look.equipment_of_name "keeper-a"))
     | Error detail -> fail detail);
    check string "rollback portrait read preserves ledger bytes" before_portrait (bytes config);
    write_config config shop;
    check int "a read still follows the recorded decay interval" 300 (account ()).balance_milli;
    check string "a requested Off policy is not published by a read" before_portrait (bytes config);
    (match Candle_equipment.equip ~now ~base_path ~keeper ~slot:(Item.slot item) ~choice:E.Default with
     | Ok receipt -> check bool "an explicit equipment write closes the old policy interval" true receipt.changed
     | Error error -> fail (Candle_equipment.error_to_string error));
    clock := start +. 28800.;
    check int "explicit Off preserves the money after its fact" 300 (account ()).balance_milli;
    let policy_facts = events config |> List.filter_map (fun (event : E.t) -> match event.body with
      | E.Half_life_set policy -> Some policy
      | E.Snapshot _ | E.Payout_owed _ | E.Candidates _ | E.Candidates_fenced _ | E.Candidate_window_held _ | E.Candidate_window_released _ | E.Unattributed _ | E.Paid _
      | E.Payout_failed _ | E.Purchased _ | E.Granted _ | E.Gifted _ | E.Gifted_item _ | E.Equipped _ -> None) in
    check int "only historical Off, Hours and restored Off are recorded" 3 (List.length policy_facts))
;;

let test_purchase_reprices_each_cursor_attempt () =
  List.iter (fun remove_price ->
    with_workspace (fun _ _ config ->
      credit config ~goal:"retry-price-funding" ~keeper:"keeper-a" 2000;
      let keeper=ok (Keeper_id.Keeper_name.of_string "keeper-a") in
      let item=match Item.of_id "glasses" with Some item -> item | None -> fail "missing glasses" in
      let changed=ref false and competing_bytes=ref "" in
      let now () =
        if not !changed then (
          changed:=true;
          write_config config (if remove_price then "" else "\n[shop.prices_milli]\nglasses = 700\n");
          (* Append after purchase read but before its CAS append, through the
             real ledger API, so the purchase must ask its callback again. *)
          append config [{E.at;body=E.Half_life_set Candle_decay.Off}];
          competing_bytes:=bytes config);
        Ptime.to_float_s (Candle_time.to_ptime at) in
      let result=Candle_shop.purchase ~now ~base_path:config.Workspace.base_path ~keeper ~item in
      if remove_price then (
        check bool "repricing to unpriced refuses the retried purchase" true
          (match result with Error (Candle_shop.Unpriced _) -> true | _ -> false);
        check string "refused retry writes no monetary event" !competing_bytes (bytes config))
      else (
        let receipt=match result with Ok receipt -> receipt | Error error -> fail (Candle_shop.error_to_string error) in
        check int "retry charges current explicit price" 700 receipt.amount_milli;
        check int "retry debits current price exactly once" 1300 receipt.account.balance_milli;
        check int "one durable purchase follows contended cursor" 1
          (List.length (List.filter (fun (event : E.t) -> match event.body with
            | E.Purchased _ -> true | _ -> false) (events config)))))) [false;true]
;;

let test_tool_surface_is_eager () =
  List.iter
    (fun name ->
       check
         bool
         (name ^ " is visible on the Keeper surface")
         true
         (List.exists
            (fun (schema : Masc_domain.tool_schema) -> schema.name = name)
            (Keeper_tool_descriptor.model_visible_schemas ()));
       check
         bool
         (name ^ " is always loaded")
         true
         (Keeper_tool_descriptor.declared_loading_of_model_name name
          = Tool_definition_toml.Always_loaded))
    [ "keeper_candle_balance"; "keeper_candle_catalog"; "keeper_candle_purchase" ]
;;

let test_account_decay_and_supply_scaled_pricing () =
  with_workspace (fun _ _ config ->
    let base_path = config.Workspace.base_path in
    let start = Ptime.to_float_s (Candle_time.to_ptime at) in
    let clock = ref start in
    let now () = !clock in
    let keeper_a = ok (Keeper_id.Keeper_name.of_string "keeper-a") in
    let glasses = match Item.of_id "glasses" with Some i -> i | None -> fail "missing glasses" in
    let crown = match Item.of_id "crown" with Some i -> i | None -> fail "missing crown" in
    let shop =
      {|
[shop.prices_milli]
glasses = 400
crown = 800
[shop.pricing]
mode = "supply_scaled"
target_per_keeper_milli = 1000
min_permille = 250
max_permille = 2000
rounding = "down"
|}
    in
    write_config_half_life config ~half_life:"1" shop;
    (* Initially no keeper is funded: account has 0 balance, 0 decayed, half_life Hours 1, last_event_at None *)
    let initial_acct = match Candle_shop.account ~now ~base_path ~keeper:keeper_a with
      | Ok a -> a | Error e -> fail (Candle_shop.error_to_string e) in
    check int "initial balance 0" 0 initial_acct.balance_milli;
    check string "initial decayed 0" "0" (Z.to_string initial_acct.decayed_milli);
    check bool "initial half_life is Hours 1" true (initial_acct.half_life = Candle_decay.Hours 1);
    check bool "initial last_event_at is None" true (initial_acct.last_event_at = None);
    let initial_tool_json = balance config "keeper-a" in
    check string "tool json decayed_milli" "0" U.(member "decayed_milli" initial_tool_json |> to_string);
    check int "tool json half_life" 1 U.(member "half_life" initial_tool_json |> to_int);
    check bool "tool json last_event_at is null" true (U.member "last_event_at" initial_tool_json = `Null);
    (* A real money write starts the configured decay interval at t=start;
       reading the account above did not publish it. *)
    (match Candle_grant.grant ~now ~base_path ~keeper:keeper_a
        ~amount_milli:400 ~reason:"deflation funding" with
     | Ok _ -> ()
     | Error error -> fail (Candle_grant.error_to_string error));
    let funded_acct = match Candle_shop.account ~now ~base_path ~keeper:keeper_a with
      | Ok a -> a | Error e -> fail (Candle_shop.error_to_string e) in
    check int "funded balance 400" 400 funded_acct.balance_milli;
    (* After 1 hour (t = start + 3600), keeper-a's 400 decays to 200 (decayed_milli = 200).
       Active keepers = 1, total_supply_milli = 200.
       raw_permille = 200 * 1000 / 1000 = 200 -> clamped to min_permille = 250!
       Effective price of glasses (base 400) = 400 * 250 / 1000 = 100!
       Under fixed pricing (400), keeper-a (balance 200) could NOT afford glasses.
       Under supply_scaled pricing (100), keeper-a CAN afford glasses! *)
    clock := start +. 3600.;
    let cat = match Candle_shop.catalog ~now ~base_path with
      | Ok c -> c | Error e -> fail (Candle_shop.error_to_string e) in
    let glasses_entry = List.find (fun (e : Candle_shop.catalog_entry) -> e.item = glasses) cat in
    check bool "deflation scales glasses price from 400 down to min_permille (100)" true
      (glasses_entry.price = Candle_config.Priced 100);
    let receipt_deflation = match Candle_shop.purchase ~now ~base_path ~keeper:keeper_a ~item:glasses with
      | Ok r -> r | Error e -> fail (Candle_shop.error_to_string e) in
    check int "deflationary purchase debited effective price 100" 100 receipt_deflation.amount_milli;
    check int "remaining balance is 200 - 100 = 100" 100 receipt_deflation.account.balance_milli;
    check string "cumulative decayed_milli is 200" "200"
      (Z.to_string receipt_deflation.account.decayed_milli);
    check bool "half_life is Hours 1" true
      (receipt_deflation.account.half_life = Candle_decay.Hours 1);
    check (option string) "last_event_at is purchase timestamp"
      (Some (Candle_time.to_rfc3339 receipt_deflation.purchased_at))
      (Option.map Candle_time.to_rfc3339 receipt_deflation.account.last_event_at);
    (* Now test inflation: grant keeper-a 4900 milli-Candles at t = start + 3600 so balance is 5000.
       Active keepers = 1, total_supply = 5000 -> raw_permille = 5000 -> clamped to max_permille = 2000 (2.0x).
       Effective price of crown (base 800) = 800 * 2000 / 1000 = 1600.
       Gifting 1 milli-Candle to dust-keeper (balance 1 < min_active_balance_milli 100) must NOT inflate active_keepers! *)
    let grant_at = receipt_deflation.purchased_at in
    append config
      [ { E.at = grant_at
        ; body = E.Granted { keeper = "keeper-a"; amount_milli = 4900; reason = "inflation-test" }
        }
      ; { E.at = grant_at
        ; body =
            E.Gifted
              { from_keeper = "keeper-a"
              ; to_keeper = "dust-keeper"
              ; amount_milli = 1
              ; reason = "dust-sybil-probe"
              }
        }
      ];
    (* Refused when expected_price_milli is lower than the actual scaled price (1600) *)
    (match
       Candle_shop.purchase_with_expected_price
         ~expected_price_milli:(Some 800)
         ~now
         ~base_path
         ~keeper:keeper_a
         ~item:crown
     with
     | Error (Candle_shop.Price_changed { expected_milli = 800; actual_milli = 1600; _ }) -> ()
     | Ok _ | Error _ -> fail "expected Price_changed when effective price exceeds expected_price_milli");
    let receipt_inflation =
      match
        Candle_shop.purchase_with_expected_price
          ~expected_price_milli:(Some 1600)
          ~now
          ~base_path
          ~keeper:keeper_a
          ~item:crown
      with
      | Ok r -> r
      | Error e -> fail (Candle_shop.error_to_string e)
    in
    check int "inflationary purchase debited capped effective price 1600" 1600 receipt_inflation.amount_milli;
    check int "remaining balance after 1 gift and 1600 debit from 5000 is 3399" 3399 receipt_inflation.account.balance_milli;
    check (list (triple string string int)) "ledger Recorded exact debited amounts"
      [ "keeper-a", "glasses", 100; "keeper-a", "crown", 1600 ]
      (purchases config);
    (* Close the decaying interval at t = start + 3600 so the wall-clock tool call
       sees the 3399 balance (2.0x cap) without decaying across real calendar days. *)
    write_config config shop;
    (match Candle_equipment.equip ~now ~base_path ~keeper:keeper_a ~slot:(Item.slot crown)
        ~choice:(E.Item crown) with
     | Ok _ -> ()
     | Error error -> fail (Candle_equipment.error_to_string error));
    rejected
      "price_changed"
      (call
         config
         "keeper-a"
         "keeper_candle_purchase"
         (`Assoc [ "item", `String "crown"; "expected_price_milli", `Int 800 ])))
;;

let () =
  match Array.to_list Sys.argv with
  | [ _; "--replay-candle-account"; base_path; keeper_name ] ->
    Candle_status.install_appraiser_check (fun () -> Ok ());
    let result =
      Keeper_candle_tools.handle
        ~operation:Keeper_candle_tools.Balance
        ~base_path
        ~keeper_name
        ~keeper_names:(Ok [])
        ~tool_name:"keeper_candle_balance"
        ~start_time:(Tool_timing.start ())
        ~args:(`Assoc [])
    in
    if Tool_result.is_success result
    then print_endline (Yojson.Safe.to_string (Tool_result.data result))
    else (
      prerr_endline (Tool_result.message result);
      exit 1)
  | _ ->
    run
      "candle_purchase_flow"
      [ ( "public tools and ledger"
        , [ test_case "appraiser outage preserves wallet, shop and equipment" `Quick
              test_appraiser_outage_preserves_wallet_and_equipment
          ; test_case "purchase reprices every real cursor retry" `Quick test_purchase_reprices_each_cursor_attempt
          ; test_case
              "recorded decay keeps purchase ownership and portrait equipment coherent" `Quick
              test_policy_intervals_preserve_purchase_and_equipped_ownership
          ; test_case
              "account decay observation and supply-scaled pricing under deflation and inflation" `Quick
              test_account_decay_and_supply_scaled_pricing
          ; test_case
              "purchase debits self and survives a process restart"
              `Quick
              test_tool_purchase_and_restart
          ; test_case
              "concurrent different items cannot overspend"
              `Quick
              test_concurrent_distinct_purchases
          ; test_case
              "concurrent duplicate purchase cannot charge twice"
              `Quick
              test_concurrent_same_purchase
          ; test_case
              "prices are explicit and missing items remain unpriced"
              `Quick
              test_explicit_prices_and_unpriced_items
          ; test_case "buy and wear at the configured slot price" `Quick test_slot_price_and_wear
          ; test_case
              "large tool amounts stay exact decimal strings"
              `Quick
              test_large_tool_amounts_remain_exact
          ; test_case
              "corrupt rows and partial tails are never repaired by reads or purchase"
              `Quick
              test_corruption_and_partial_tail_are_read_only
          ; test_case
              "replay and append require durable payout authority"
              `Quick
              test_settlement_replay_requires_durable_authority
          ; test_case
              "Keeper and authenticated MCP routes use trusted self"
              `Quick
              test_keeper_dispatch_and_mcp_use_trusted_self
          ; test_case
              "balance catalog and purchase are eager Keeper tools"
              `Quick
              test_tool_surface_is_eager
          ] )
      ]
;;
