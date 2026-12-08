(** One retention window decides which JSONL day files get deleted.

    The startup prune, the periodic prune, the orphan hygiene sweep and the
    tool metrics hydration all act on it. They used to read it through two
    readers with their own precedence and default, so one could delete files
    another still expected to keep.

    They now share {!Env_config_runtime_services.Maintenance.jsonl_retention_days},
    a file-owned registry row: the workspace runtime.toml, through the boot
    store its load fills, then the runtime.toml this build carries. This
    suite pins the reader (the shipped window, a stored value winning, the
    process environment ignored, malformed input failing closed), what the
    runtime.toml load accepts for [maintenance], and the prune pass reading
    the same window. *)

open Alcotest

module Maintenance = Env_config_runtime_services.Maintenance

let store_name = Maintenance.jsonl_retention_days_env

let shipped_window () = Shipped_runtime_toml.int Maintenance.jsonl_retention_days_toml_key

let with_env = Masc_test_deps.with_process_env

(* The window as the runtime.toml load leaves it: [values] in the boot store,
   every registry row declared file-owned. *)
let with_stored values f = Masc_test_deps.with_file_owned_values values f

let test_nothing_stored_yields_the_shipped_window () =
  with_stored [] @@ fun () ->
  check int "the window this build's runtime.toml ships" (shipped_window ())
    (Maintenance.jsonl_retention_days ())

let test_a_stored_window_wins () =
  with_stored [ store_name, "7" ] @@ fun () ->
  check int "the stored window" 7 (Maintenance.jsonl_retention_days ())

let test_the_environment_does_not_reach_the_window () =
  with_env store_name (Some "9") @@ fun () ->
  with_stored [] @@ fun () ->
  check int "the environment is not read" (shipped_window ())
    (Maintenance.jsonl_retention_days ())

(* Malformed input fails closed instead of silently substituting the default. *)
let test_unparseable_fails_closed () =
  with_stored [ store_name, "thirty" ] @@ fun () ->
  match Maintenance.jsonl_retention_days () with
  | _ -> fail "non-numeric retention days must raise Config_error"
  | exception Env_config_core.Config_error _ -> ()

let rec mkdir_p dir =
  if not (Sys.file_exists dir) then begin
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o755
  end

let rec remove_tree path =
  if Sys.is_directory path then begin
    Array.iter (fun entry -> remove_tree (Filename.concat path entry)) (Sys.readdir path);
    Unix.rmdir path
  end
  else Sys.remove path

(* A base path whose runtime.toml holds [toml]. [toml] = None leaves the
   file out. *)
let with_base_path ~toml f =
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc_retention_pass_%d_%.0f" (Unix.getpid ()) (Unix.gettimeofday ()))
  in
  mkdir_p base_path;
  with_env "MASC_CONFIG_DIR" None @@ fun () ->
  Fun.protect ~finally:(fun () -> remove_tree base_path) @@ fun () ->
  (match toml with
   | None -> ()
   | Some content ->
     let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
     mkdir_p (Filename.dirname path);
     let oc = open_out path in
     Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content));
  f base_path

let load ~toml =
  Config_boot_overrides.reset_for_tests ();
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests @@ fun () ->
  with_base_path ~toml:(Some toml) @@ fun base_path ->
  match Keeper_runtime_config.load_and_apply ~base_path with
  | Ok _ -> Ok (Maintenance.jsonl_retention_days ())
  | Error failure -> Error (Keeper_runtime_config.load_failure_to_string failure)

let test_the_load_applies_a_positive_window () =
  match load ~toml:"[maintenance]\njsonl_retention_days = 7\n" with
  | Ok days -> check int "the loaded window reaches the reader" 7 days
  | Error message -> failf "a positive window was refused: %s" message

let refused label toml =
  match load ~toml with
  | Ok days -> failf "%s was applied as %d" label days
  | Error message ->
    check bool (label ^ " names the key") true
      (Astring.String.is_infix ~affix:"maintenance." message)

let test_the_load_refuses_zero () = refused "zero" "[maintenance]\njsonl_retention_days = 0\n"

let test_the_load_refuses_a_string () =
  refused "a string" "[maintenance]\njsonl_retention_days = \"seven\"\n"

let test_the_load_refuses_an_unknown_key () =
  refused "an unknown key" "[maintenance]\nretention_dayz = 7\n"

(* A day file [age_days] old, named by the module that owns the writer's
   day-file layout. *)
let write_day_file location ~age_days =
  let ts = Unix.gettimeofday () -. (float_of_int age_days *. Masc_time_constants.day) in
  let dated = Dated_jsonl.Store.dated_path location ~ts in
  mkdir_p (Filename.dirname dated.Dated_jsonl.Store.path);
  let oc = open_out dated.path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc "{}\n");
  dated.path

module Prune = Server_runtime_startup_maintenance

(* The pass both prunes call, run with [values] in the boot store. *)
let with_prune_pass values f =
  with_stored values @@ fun () ->
  with_base_path ~toml:None @@ fun base_path ->
  let masc_root = Filename.concat base_path ".masc" in
  let audit = Dated_jsonl.Store.(at (root_of_masc_dir masc_root) Root.Audit) in
  let ten_days_old = write_day_file audit ~age_days:10 in
  let three_days_old = write_day_file audit ~age_days:3 in
  Eio_main.run @@ fun _env ->
  f (Prune.prune_jsonl_at_resolved_window ~base_path) ~ten_days_old ~three_days_old

let test_the_shared_pass_prunes_at_the_stored_window () =
  with_prune_pass [ store_name, "7" ] @@ fun outcome ~ten_days_old ~three_days_old ->
  check int "the pass uses the stored window" 7 outcome.Prune.days;
  check bool "a day file older than the window is gone" false (Sys.file_exists ten_days_old);
  check bool "a day file inside the window stays" true (Sys.file_exists three_days_old)

let test_the_shared_pass_keeps_the_shipped_window_without_a_value () =
  with_prune_pass [] @@ fun outcome ~ten_days_old ~three_days_old ->
  check int "the pass uses the shipped window" (shipped_window ()) outcome.Prune.days;
  check bool "a ten-day-old file stays under the shipped window" true
    (Sys.file_exists ten_days_old);
  check bool "a three-day-old file stays under the shipped window" true
    (Sys.file_exists three_days_old)

let () =
  run
    "jsonl_retention_window"
    [ ( "reader"
      , [ test_case "nothing stored yields the shipped window" `Quick
            test_nothing_stored_yields_the_shipped_window
        ; test_case "a stored window wins" `Quick test_a_stored_window_wins
        ; test_case "the environment does not reach the window" `Quick
            test_the_environment_does_not_reach_the_window
        ; test_case "unparseable fails closed" `Quick test_unparseable_fails_closed
        ] )
    ; ( "load"
      , [ test_case "the load applies a positive window" `Quick
            test_the_load_applies_a_positive_window
        ; test_case "the load refuses zero" `Quick test_the_load_refuses_zero
        ; test_case "the load refuses a string" `Quick test_the_load_refuses_a_string
        ; test_case "the load refuses an unknown key" `Quick
            test_the_load_refuses_an_unknown_key
        ] )
    ; ( "prune pass"
      , [ test_case "the shared pass prunes at the stored window" `Quick
            test_the_shared_pass_prunes_at_the_stored_window
        ; test_case "the shared pass keeps the shipped window without a value" `Quick
            test_the_shared_pass_keeps_the_shipped_window_without_a_value
        ] )
    ]
