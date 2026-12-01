(** Miscellaneous Module Coverage Tests

    Tests for smaller utility modules:
    - Log: logging utilities
    - Config: schema registry helpers
    - Env_config: environment configuration
*)

open Alcotest

module Log = Log
module Config = Masc.Config
module Env_config = Env_config

(* ============================================================
   Log Tests
   ============================================================ *)

let test_log_level_to_string () =
  check string "debug" "DEBUG" (Log.level_to_string Log.Debug);
  check string "info" "INFO" (Log.level_to_string Log.Info);
  check string "warn" "WARN" (Log.level_to_string Log.Warn);
  check string "error" "ERROR" (Log.level_to_string Log.Error)

let test_log_level_of_string_opt () =
  check bool "debug" true (Log.level_of_string_opt "DEBUG" = Some Log.Debug);
  check bool "info" true (Log.level_of_string_opt "INFO" = Some Log.Info);
  check bool "warn" true (Log.level_of_string_opt "WARN" = Some Log.Warn);
  check bool "warning" true (Log.level_of_string_opt "WARNING" = Some Log.Warn);
  check bool "error" true (Log.level_of_string_opt "ERROR" = Some Log.Error);
  check bool "opt garbage is None" true (Log.level_of_string_opt "debg" = None);
  check bool "opt valid is Some" true
    (Log.level_of_string_opt " DEBUG " = Some Log.Debug)

let test_log_level_of_string_opt_lowercase () =
  check bool "debug lower" true (Log.level_of_string_opt "debug" = Some Log.Debug);
  check bool "info lower" true (Log.level_of_string_opt "info" = Some Log.Info);
  check bool "warn lower" true (Log.level_of_string_opt "warn" = Some Log.Warn)

let test_log_level_to_int () =
  check bool "debug < info" true (Log.level_to_int Log.Debug < Log.level_to_int Log.Info);
  check bool "info < warn" true (Log.level_to_int Log.Info < Log.level_to_int Log.Warn);
  check bool "warn < error" true (Log.level_to_int Log.Warn < Log.level_to_int Log.Error)

let test_log_event_class_to_string () =
  check string "routine" "routine" (Log.event_class_to_string Log.Routine)

let test_log_should_log () =
  Log.set_level Log.Info;
  check bool "info logged at info" true (Log.should_log Log.Info);
  check bool "warn logged at info" true (Log.should_log Log.Warn);
  check bool "error logged at info" true (Log.should_log Log.Error);
  check bool "debug not logged at info" false (Log.should_log Log.Debug)

let test_log_set_level () =
  Log.set_level Log.Error;
  check bool "debug not logged" false (Log.should_log Log.Debug);
  check bool "info not logged" false (Log.should_log Log.Info);
  check bool "warn not logged" false (Log.should_log Log.Warn);
  check bool "error logged" true (Log.should_log Log.Error);
  Log.set_level Log.Info (* Reset to default *)

let test_log_set_level_from_string () =
  Log.set_level_from_string "debug";
  check bool "debug logged" true (Log.should_log Log.Debug);
  Log.set_level_from_string "error";
  check bool "debug not logged" false (Log.should_log Log.Debug);
  Log.set_level Log.Info (* Reset to default *)

let test_log_timestamp () =
  let ts = Log.timestamp () in
  (* Format: YYYY-MM-DD HH:MM:SS *)
  check bool "length >= 19" true (String.length ts >= 19);
  check bool "contains dash" true (String.contains ts '-');
  check bool "contains colon" true (String.contains ts ':')

let test_log_routine_tagged_entry () =
  let expected =
    match Sys.getenv_opt Log.routine_level_env_key with
    | None -> Some Log.Debug
    | Some value ->
      (match String.lowercase_ascii (String.trim value) with
       | "off" | "none" | "silent" -> None
       | _ -> Some (Option.value (Log.level_of_string_opt value) ~default:Log.Debug))
  in
  let module_level =
    Option.bind (Sys.getenv_opt "MASC_LOG_KEEPER_LEVEL") Log.level_of_string_opt
    |> Option.value ~default:Log.Debug
  in
  let expected = Option.bind expected (fun level ->
    if Log.level_to_int level >= Log.level_to_int module_level then Some level else None)
  in
  let since_seq = (Log.Ring.bounds ()).total - 1 in
  Fun.protect ~finally:(fun () -> Log.set_level Log.Info) (fun () ->
    Log.set_level Log.Debug;
    Log.Keeper.routine ~details:(`Assoc [ "sample", `String "yes" ]) "routine-test-%d" 42);
  let entries =
    Log.Ring.recent ~module_filter:"Keeper" ~since_seq ()
    |> List.filter (fun (e : Log.Ring.entry) -> String.equal e.message "routine-test-42")
  in
  match expected, entries with
  | None, [] -> ()
  | Some level, [entry] ->
    check string "module" "Keeper" entry.module_name;
    check string "level" (Log.level_to_string level) (Log.level_to_string entry.level);
    check (option string) "routine details tag" (Some "routine")
      (Yojson.Safe.Util.(member "event_class" entry.details |> to_string_option))
  | expected, entries ->
    failf "expected %d routine records, found %d"
      (if Option.is_some expected then 1 else 0) (List.length entries)

(* ============================================================
   Config Tests
   ============================================================ *)

let test_config_default () =
  check bool "schemas exist" true (List.length Config.all_tool_schemas > 0)

let test_config_to_json () =
  let names = Config.all_tool_names () in
  check bool "pause status omitted from public names" false (List.mem "masc_pause_status" names)

let test_config_of_json () =
  let visible = Config.visible_tool_schemas () in
  check bool "visible non-empty" true (List.length visible > 0)


let test_env_session_max_age () =
  let max_age = Env_config.Session.max_age_seconds in
  check bool "positive max_age" true (max_age > 0.0)

let test_env_get_string () =
  let v = Env_config.get_string ~default:"fallback" "NONEXISTENT_VAR_12345" in
  check string "fallback value" "fallback" v

let test_env_get_int () =
  let v = Env_config.get_int ~default:42 "NONEXISTENT_VAR_12345" in
  check int "fallback value" 42 v

let test_env_get_float () =
  let v = Env_config.get_float ~default:3.14 "NONEXISTENT_VAR_12345" in
  check bool "fallback value" true (abs_float (v -. 3.14) < 0.001)

let test_env_get_bool () =
  let v = Env_config.get_bool ~default:true "NONEXISTENT_VAR_12345" in
  check bool "fallback value" true v

(* ============================================================
   Test Runners
   ============================================================ *)

let () =
  run "Misc Coverage" [
    "log.level", [
      test_case "to_string" `Quick test_log_level_to_string;
      test_case "of_string_opt" `Quick test_log_level_of_string_opt;
      test_case "of_string_opt lowercase" `Quick test_log_level_of_string_opt_lowercase;
      test_case "to_int ordering" `Quick test_log_level_to_int;
      test_case "event_class_to_string" `Quick test_log_event_class_to_string;
    ];
    "log.logging", [
      test_case "should_log" `Quick test_log_should_log;
      test_case "set_level" `Quick test_log_set_level;
      test_case "set_level_from_string" `Quick test_log_set_level_from_string;
      test_case "timestamp" `Quick test_log_timestamp;
    ];
    "keeper-routine", [
      test_case "routine tagged entry" `Quick test_log_routine_tagged_entry;
    ];
    "config", [
      test_case "default" `Quick test_config_default;
      test_case "to_json" `Quick test_config_to_json;
    ];
    "env_config.session", [
      test_case "max_age" `Quick test_env_session_max_age;
    ];
    "env_config.helpers", [
      test_case "get_string" `Quick test_env_get_string;
      test_case "get_int" `Quick test_env_get_int;
      test_case "get_float" `Quick test_env_get_float;
      test_case "get_bool" `Quick test_env_get_bool;
    ];
    ( "defined but never registered until task-1768",
        [ Alcotest.test_case "config of json" `Quick test_config_of_json
        ] );
  ]
