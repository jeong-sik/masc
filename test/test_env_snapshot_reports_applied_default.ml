(** The rows the [masc_config] tool answers with, compared with the settings
    the server reads. *)

open Alcotest

let rows () =
  Env_config_snapshot.all_categories ()
  |> List.concat_map (fun (category, rows) ->
    List.map (fun row -> category, row) (Yojson.Safe.Util.to_list rows))
;;

let text name row = Yojson.Safe.Util.(row |> member name |> to_string_option)

(* What an operator would type: the runtime.toml key, else the variable. *)
let label row =
  match text "key" row, text "env" row with
  | Some name, _ | None, Some name -> name
  | None, None -> fail "a row names neither a key nor a variable"
;;

let row_of name =
  match List.filter (fun (_, row) -> String.equal (label row) name) (rows ()) with
  | [ (_, row) ] -> row
  | found -> failf "%s has %d rows" name (List.length found)
;;

let setting_label (setting : Keeper_runtime_setting_registry.setting) =
  Option.value (Keeper_runtime_setting_registry.toml_key_opt setting) ~default:setting.env_name
;;

let reported () = List.map (fun (_, row) -> label row) (rows ())

(* A knob the server reads and the registry does not hold would be missing
   here. *)
let test_every_knob_is_reported () =
  let reported = reported () in
  let missing =
    List.map Env_setting.Int_knob.toml_key Env_setting.Int_knob.all
    @ List.map Env_setting.Float_knob.toml_key Env_setting.Float_knob.all
    |> List.filter (fun key -> not (List.mem key reported))
  in
  check (list string) "knobs missing from the rows" [] missing
;;

(* Every runtime setting registry row reaches the operator once. The snapshot
   used to pick registry rows by an env-name prefix and restate others by hand:
   the three MASC_H2_* rows were never listed, and the HTTPS, TLS and OTel rows
   were written a second time with their own wording. *)
let test_every_registry_row_is_reported_once () =
  let reported = reported () in
  let wrong =
    Keeper_runtime_setting_registry.all
    |> List.filter_map (fun (setting : Keeper_runtime_setting_registry.setting) ->
      let name = setting_label setting in
      match List.length (List.filter (String.equal name) reported) with
      | 1 -> None
      | n -> Some (Printf.sprintf "%s x%d" name n))
  in
  check (list string) "registry rows not reported exactly once" [] wrong
;;

(* The check above walks the registry, so a hand-written row could be listed
   twice without failing it. Four log/telemetry knobs were: two hand lists
   landed in the "runtime" category, so an operator read the same row twice in
   one section. *)
let test_no_category_lists_a_knob_twice () =
  let rows = List.map (fun (category, row) -> category, label row) (rows ()) in
  let duplicated =
    rows
    |> List.filter_map (fun (category, name) ->
      let n =
        List.length
          (List.filter
             (fun (c, l) -> String.equal c category && String.equal l name)
             rows)
      in
      if n > 1 then Some (Printf.sprintf "%s in %s x%d" name category n) else None)
    |> List.sort_uniq String.compare
  in
  check (list string) "knobs a category lists more than once" [] duplicated
;;

(* A knob an operator finds in two sections must not answer "what happens when I
   leave this unset" differently in each. MASC_LOG_LEVEL said "(auto)" in one row
   and "(none)" in the other while the reader leaves the level at info. *)
let test_shared_knobs_agree_on_default () =
  let rows = List.map (fun (_, row) -> label row, text "default" row) (rows ()) in
  let disagreeing =
    rows
    |> List.map fst
    |> List.sort_uniq String.compare
    |> List.filter (fun name ->
      List.length
        (List.sort_uniq
           (Option.compare String.compare)
           (List.filter_map
              (fun (n, default) -> if String.equal n name then Some default else None)
              rows))
      > 1)
  in
  check (list string) "knobs reported with more than one default" [] disagreeing
;;

(* A Keeper read a variable's name here and set it, and nothing changed: the
   server reads that setting from runtime.toml alone. A row names a variable
   only where exporting one does something. *)
let test_a_file_only_setting_names_no_variable () =
  let module Heartbeat = Env_config_keeper.KeeperRuntime in
  Masc_test_deps.with_process_env Heartbeat.snapshot_sec_env (Some "600") (fun () ->
    Masc_test_deps.with_file_owned_values
      [ Heartbeat.snapshot_sec_env, "120" ]
      (fun () ->
         let row = row_of Heartbeat.snapshot_sec_toml_key in
         check (option string) "no variable is named" None (text "env" row);
         check (option string) "the file's value" (Some "120") (text "value" row);
         check (option string) "from the file" (Some "toml") (text "source" row)))
;;

let test_a_setting_that_reads_a_variable_names_it () =
  let module Otel = Env_config_runtime.Otel in
  let row value =
    Masc_test_deps.with_process_env Otel.enabled_env value (fun () ->
      Masc_test_deps.with_saved_value Otel.enabled_env "true" (fun () ->
        row_of Otel.enabled_toml_key))
  in
  let exported = row (Some "false") in
  check (option string) "the variable" (Some Otel.enabled_env) (text "env" exported);
  check (option string) "the exported value wins" (Some "false") (text "value" exported);
  check (option string) "from the variable" (Some "env") (text "source" exported);
  let saved = row None in
  check (option string) "else the file's value" (Some "true") (text "value" saved);
  check (option string) "from the file" (Some "toml") (text "source" saved)
;;

(* The value shown is the one the server uses, so a value it refuses is not
   shown as though it were in use. *)
let test_a_refused_value_is_an_error () =
  let module Keepalive = Env_config_keeper.KeeperKeepalive in
  Masc_test_deps.with_file_owned_values [ Keepalive.interval_sec_env, "0" ] (fun () ->
    let row = row_of Keepalive.interval_sec_toml_key in
    check (option string) "no value" None (text "value" row);
    check bool "the reason" true (Option.is_some (text "error" row)))
;;

let test_a_credential_shows_only_that_it_is_set () =
  let name = "BRAVE_SEARCH_API_KEY" in
  Masc_test_deps.with_process_env name (Some "a-secret") (fun () ->
    check (option string) "set" (Some "(set)") (text "value" (row_of name)));
  Masc_test_deps.with_process_env name None (fun () ->
    check (option string) "not set" (Some "(none)") (text "value" (row_of name)));
  Masc_test_deps.with_process_env
    (Env_setting.String_opt_knob.env_name Imessage_self_chat_guid)
    (Some "a-chat-handle")
    (fun () ->
       check
         (option string)
         "a chat handle"
         (Some "(set)")
         (text "value" (row_of "imessage.self_chat_guid")))
;;

(* The other way round from a registry setting: the connector takes its
   variable only for a key the file leaves out. *)
let test_an_imessage_setting_comes_from_the_file_first () =
  let module Imessage = Env_config_imessage in
  let previous = Imessage.runtime_config () in
  Fun.protect
    ~finally:(fun () -> Imessage.configure_runtime_config previous)
    (fun () ->
       Masc_test_deps.with_process_env
         (Env_setting.String_opt_knob.env_name Imessage_cursor_path)
         (Some "/from/the/shell")
         (fun () ->
            let value_and_source config =
              Imessage.configure_runtime_config config;
              let row = row_of "imessage.cursor_path" in
              text "value" row, text "source" row
            in
            check
              (pair (option string) (option string))
              "the file names it"
              (Some "/from/the/file", Some "toml")
              (value_and_source
                 { Imessage.empty_runtime_config with
                   cursor_path = Some "/from/the/file"
                 });
            check
              (pair (option string) (option string))
              "the file leaves it out"
              (Some "/from/the/shell", Some "env")
              (value_and_source Imessage.empty_runtime_config)))
;;

let test_one_category_is_read_alone () =
  let categories json =
    Yojson.Safe.Util.(json |> member "categories" |> to_assoc |> List.map fst)
  in
  check
    (list string)
    "the one asked for"
    [ "keeper" ]
    (categories (Env_config_snapshot.to_json ~cat:"keeper" ()));
  check
    (list string)
    "every category"
    Env_config_snapshot.valid_config_category_strings
    (categories (Env_config_snapshot.to_json ()))
;;

let () =
  run
    "env snapshot reports the applied default"
    [ ( "operator snapshot"
      , [ test_case
            "every knob the server reads is reported"
            `Quick
            test_every_knob_is_reported
        ; test_case
            "every registry row is reported once"
            `Quick
            test_every_registry_row_is_reported_once
        ; test_case
            "no category lists a knob twice"
            `Quick
            test_no_category_lists_a_knob_twice
        ; test_case
            "knobs shared by two sections agree on the default"
            `Quick
            test_shared_knobs_agree_on_default
        ; test_case
            "a setting only the file sets names no variable"
            `Quick
            test_a_file_only_setting_names_no_variable
        ; test_case
            "a setting that reads a variable names it"
            `Quick
            test_a_setting_that_reads_a_variable_names_it
        ; test_case "a refused value is an error" `Quick test_a_refused_value_is_an_error
        ; test_case
            "a credential shows only that it is set"
            `Quick
            test_a_credential_shows_only_that_it_is_set
        ; test_case
            "an iMessage setting comes from the file first"
            `Quick
            test_an_imessage_setting_comes_from_the_file_first
        ; test_case "one category is read alone" `Quick test_one_category_is_read_alone
        ] )
    ]
;;
