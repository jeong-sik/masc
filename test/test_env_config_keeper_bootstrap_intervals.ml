(** Keeper listener retry configuration and autoboot warmup behavior. *)

open Alcotest

module KB = Env_config_keeper.KeeperBootstrap
module Boot = Server_bootstrap_loops.For_testing

let approx = float 0.001

(* As the server holds a runtime.toml value: the loader declares the name
   file-owned and stores the value, so the stored value alone feeds the
   reader. *)
let with_file_value name value f =
  Config_boot_overrides.reset_for_tests ();
  Config_boot_overrides.declare_file_owned [ name ];
  Config_boot_overrides.set_typed name (Config_boot_overrides.Float value);
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests f

let test_file_value_reaches_listener_retry () =
  with_file_value KB.keeper_listener_retry_interval_sec_env 0.5 (fun () ->
    check approx "the file's listener retry reaches the reader" 0.5
      (KB.keeper_listener_retry_interval_sec ()))

let test_polling_floor () =
  with_file_value KB.keeper_listener_retry_interval_sec_env 0.001 (fun () ->
    check approx "the listener retry keeps its 0.05 s floor" 0.05
      (KB.keeper_listener_retry_interval_sec ()))

let test_autoboot_warmup_jitter_is_bounded_not_linear () =
  let names =
    [
      "delta";
      "omega";
      "kappa_keeper";
      "janitor";
      "omicron-improver";
      "theta0";
      "mu-king";
      "nu";
      "alpha";
      "iota";
      "fixture-keeper";
      "pi_glutton";
      "xi-hammer";
      "verifier";
    ]
  in
  let warmups =
    List.map
      (fun keeper_name ->
        Boot.autoboot_proactive_warmup_sec ~base_warmup:60
          ~stagger_window_sec:15 ~keeper_name)
      names
  in
  check bool "every warmup stays inside the 60..75s jitter window" true
    (List.for_all (fun value -> value >= 60 && value <= 75) warmups);
  check bool "last keeper is not delayed by list position" true
    (List.nth warmups 13 <= 75)

(* §L (tracker #13155): pin exact warmup outputs for fixed keeper
   names so any silent regression to native-int [acc lsl 5] (which
   wraps differently on 31-bit vs 63-bit OCaml) breaks at least one
   assertion on at least one architecture.

   Expected values come from the Int32 djb2 spec:
     [acc := Int32.logand (Int32.add (Int32.add (acc lsl 5) acc) ch)
            0x3FFF_FFFFl]

   With [base_warmup = 0, stagger_window_sec = 99] the formula
   reduces to [hash mod 100] which is itself stable across platforms
   under the Int32 implementation. *)
let test_warmup_hash_pinned_cross_platform () =
  let warmup name =
    Boot.autoboot_proactive_warmup_sec ~base_warmup:0
      ~stagger_window_sec:99 ~keeper_name:name
  in
  check int "verifier hash mod 100 (Int32 djb2)" 25 (warmup "verifier");
  check int "designer hash mod 100 (Int32 djb2)" 74 (warmup "designer");
  check int "developer hash mod 100 (Int32 djb2)" 15 (warmup "developer");
  check int "delta hash mod 100 (Int32 djb2)" 3 (warmup "delta");
  check int "janitor hash mod 100 (Int32 djb2)" 4 (warmup "janitor")

let test_autoboot_warmup_is_order_independent () =
  let warmup name =
    Boot.autoboot_proactive_warmup_sec ~base_warmup:60 ~stagger_window_sec:15
      ~keeper_name:name
  in
  (* PR #13119 review: previously this test called [warmup "verifier"]
     twice with identical inputs, which would still pass even if the
     implementation depended on list position.  The actual invariant
     is "permuting the keeper boot list does not change any individual
     keeper's warmup".  Compute warmups for an ordered name list and
     for its reverse, then assert per-name equality. *)
  let names = [
    "verifier"; "designer"; "developer"; "operator"; "supervisor";
    "tester"; "auditor"; "researcher"; "writer"; "scheduler";
  ] in
  let warmups_forward = List.map (fun n -> (n, warmup n)) names in
  let warmups_reverse = List.map (fun n -> (n, warmup n)) (List.rev names) in
  List.iter
    (fun (name, w_fwd) ->
      let w_rev = List.assoc name warmups_reverse in
      check int
        (Printf.sprintf "%s gets identical warmup regardless of list position"
           name)
        w_fwd w_rev)
    warmups_forward;
  check int "same keeper gets same warmup independent of boot order"
    (warmup "verifier") (warmup "verifier");
  check int "zero jitter keeps exact base warmup" 60
    (Boot.autoboot_proactive_warmup_sec ~base_warmup:60
       ~stagger_window_sec:0 ~keeper_name:"verifier");
  (* Coverage smoke: the test assumes the hash actually distributes
     names across the stagger window — if every name collapsed to
     a single offset the previous "no list-position dependency"
     check would degenerate to a tautology.  Assert ≥3 distinct
     warmup values across the 10-name list (with stagger=15 the
     hash buckets collide naturally; ≥3 still proves the hash is
     producing a non-trivial distribution). *)
  let distinct =
    warmups_forward
    |> List.map snd
    |> List.sort_uniq compare
    |> List.length
  in
  check bool "stagger produces ≥3 distinct warmups across 10 names" true
    (distinct >= 3)

let test_autoboot_stagger_window_scales_with_fleet_and_caps () =
  check int "zero keepers need no stagger window" 0
    (Boot.autoboot_stagger_window_sec ~keeper_count:0 ~stagger_step_sec:15
       ~max_window_sec:300);
  check int "single keeper needs no stagger window" 0
    (Boot.autoboot_stagger_window_sec ~keeper_count:1 ~stagger_step_sec:15
       ~max_window_sec:300);
  check int "zero step disables stagger window" 0
    (Boot.autoboot_stagger_window_sec ~keeper_count:40 ~stagger_step_sec:0
       ~max_window_sec:1800);
  check int "zero cap yields zero window" 0
    (Boot.autoboot_stagger_window_sec ~keeper_count:40 ~stagger_step_sec:15
       ~max_window_sec:0);
  check int "two keepers use one step interval" 15
    (Boot.autoboot_stagger_window_sec ~keeper_count:2 ~stagger_step_sec:15
       ~max_window_sec:300);
  check int "40 keepers with 15s step and 1800s cap spread across 585s" 585
    (Boot.autoboot_stagger_window_sec ~keeper_count:40 ~stagger_step_sec:15
       ~max_window_sec:1800);
  check int "40 keepers with 15s step and 300s cap clamp to 300s" 300
    (Boot.autoboot_stagger_window_sec ~keeper_count:40 ~stagger_step_sec:15
       ~max_window_sec:300);
  check int "cap smaller than one step clamps to cap" 10
    (Boot.autoboot_stagger_window_sec ~keeper_count:3 ~stagger_step_sec:15
       ~max_window_sec:10);
  check int "non-multiple cap does not over-clamp when intervals = max/step" 15
    (Boot.autoboot_stagger_window_sec ~keeper_count:2 ~stagger_step_sec:15
       ~max_window_sec:29);
  check int "non-multiple cap stays monotonic at intervals = max/step (3,4,10)" 8
    (Boot.autoboot_stagger_window_sec ~keeper_count:3 ~stagger_step_sec:4
       ~max_window_sec:10);
  check int "non-multiple cap for 40 keepers with 599s cap yields 585s" 585
    (Boot.autoboot_stagger_window_sec ~keeper_count:40 ~stagger_step_sec:15
       ~max_window_sec:599);
  check int "min_int inputs clamp safely to zero" 0
    (Boot.autoboot_stagger_window_sec ~keeper_count:min_int ~stagger_step_sec:15
       ~max_window_sec:300);
  check int "min_int step clamps safely to zero" 0
    (Boot.autoboot_stagger_window_sec ~keeper_count:40 ~stagger_step_sec:min_int
       ~max_window_sec:300);
  check int "min_int cap clamps safely to zero" 0
    (Boot.autoboot_stagger_window_sec ~keeper_count:40 ~stagger_step_sec:15
       ~max_window_sec:min_int);
  check int "overflow-safe for extreme keeper_count" 1800
    (Boot.autoboot_stagger_window_sec ~keeper_count:max_int ~stagger_step_sec:120
       ~max_window_sec:1800);
  check bool "stagger_window_sec = max_int does not wrap divisor negative" true
    (Boot.autoboot_proactive_warmup_sec ~base_warmup:0
       ~stagger_window_sec:max_int ~keeper_name:"verifier" >= 0)

let test_autoboot_fleet_spread_stays_order_independent () =
  let names = List.init 40 (fun i -> Printf.sprintf "keeper-%02d" i) in
  let window =
    Boot.autoboot_stagger_window_sec
      ~keeper_count:(List.length names)
      ~stagger_step_sec:15
      ~max_window_sec:1800
  in
  let warmups_fwd =
    List.map
      (fun name ->
        ( name,
          Boot.autoboot_proactive_warmup_sec ~base_warmup:60
            ~stagger_window_sec:window ~keeper_name:name ))
      names
  in
  let warmups_rev =
    List.map
      (fun name ->
        ( name,
          Boot.autoboot_proactive_warmup_sec ~base_warmup:60
            ~stagger_window_sec:window ~keeper_name:name ))
      (List.rev names)
  in
  check bool "every warmup stays within [60, 645]" true
    (List.for_all (fun (_, w) -> w >= 60 && w <= 645) warmups_fwd);
  List.iter
    (fun (name, w_fwd) ->
      check int
        (Printf.sprintf "%s keeps identical fleet warmup when reversed" name)
        w_fwd (List.assoc name warmups_rev))
    warmups_fwd;
  let distinct =
    warmups_fwd |> List.map snd |> List.sort_uniq compare |> List.length
  in
  check bool "40 keepers spread across >25 distinct seconds in 585s window" true
    (distinct > 25)

let () =
  run "env_config_keeper_bootstrap_intervals"
    [
      ( "listener retry",
        [
          test_case "a file value reaches the reader" `Quick
            test_file_value_reaches_listener_retry;
          test_case ">= 0.05s floor on listener retry interval" `Quick
            test_polling_floor;
        ] );
      ( "autoboot warmup fairness",
        [
          test_case "jitter bounded, not linear by boot order" `Quick
            test_autoboot_warmup_jitter_is_bounded_not_linear;
          test_case "warmup deterministic per keeper" `Quick
            test_autoboot_warmup_is_order_independent;
          test_case "Int32 hash pinned cross-platform (#13155 §L)" `Quick
            test_warmup_hash_pinned_cross_platform;
          test_case "stagger window scales with fleet size and caps at cadence"
            `Quick test_autoboot_stagger_window_scales_with_fleet_and_caps;
          test_case "40-keeper fleet warmup stays order-independent and well-spread"
            `Quick test_autoboot_fleet_spread_stays_order_independent;
        ] );
    ]
