(** Observe a Keeper routine event at the logging boundary. *)

open Alcotest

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

let () =
  run "Keeper routine logging"
    [ "keeper-routine", [ test_case "routine tagged entry" `Quick test_log_routine_tagged_entry ] ]
