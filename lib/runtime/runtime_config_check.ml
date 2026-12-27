open Runtime_config_error
open Runtime_instance
open Result.Syntax

let judged_orders (config : Runtime_schema.config) =
  let runtimes, dropped = partition_bindings config config.bindings in
  Runtime_order_admission.judge ~dropped config runtimes
;;

(* The clients the jobs would start with no number to keep to. *)
let undeclared_seats ~runtimes jobs =
  List.filter (fun (job : Runtime_schema.exact_output_lane_decl) -> job.enabled) jobs
  |> Runtime_config_load.exact_lane_cli_slot_seat_gaps ~runtimes
;;

(* A file on disk that cannot be read or parsed offers nothing to compare
   against, so every fault of the new text counts as added. A text says nothing
   of the names its orders had; who changed them does ([order_names]). *)
let judged_orders_on_disk ?order_names ~config_path () =
  match Runtime_config_file.load_file_result config_path with
  | Error _ -> Runtime_order_admission.nothing
  | Ok text ->
    (match Runtime_toml.parse_string text with
     | Error _ -> Runtime_order_admission.nothing
     | Ok config ->
       let judged = judged_orders config in
       (match order_names with
        | None -> judged
        | Some names -> Runtime_order_admission.under_names names judged))
;;

(* [called] is what a refusal calls the file, here and in the checks of a save:
   an answer over HTTP holds no path of this computer. *)
let parse ~called content =
  Runtime_toml.parse_string content
  |> Result.map_error (fun errs ->
    Printf.sprintf
      "runtime config parse failed (%s): %s"
      called
      (Runtime_config_file.runtime_parse_errors_to_string errs))
;;

let materialize ~config_path ?order_names config =
  Runtime_config_load.materialize_config
    ~purpose:(Runtime_config_load.Save { on_disk = judged_orders_on_disk ?order_names ~config_path })
    config
;;

(* The runtime half of the save precondition: TOML parse, config
   materialization, and dispatch-cap validation, with no write and no
   [set_loaded]. [validate_save_text] also checks the Skill sources. *)
let parse_and_validate_config_text ~config_path ?(called = config_path) content =
  let* config = parse ~called content in
  materialize ~config_path config |> Result.map_error (to_diagnostic_text ~config_path:called)
;;

(* Whether [toml] has the top-level table [name] as the file on disk has it.
   Two files whose tables print the same hold the same table. A file on disk
   that cannot be read or parsed counts as having none. *)
let has_table_of_disk ~config_path name toml =
  let printed toml =
    Option.map (fun table -> Otoml.Printer.to_string table) (Otoml.find_opt toml Fun.id [ name ])
  in
  let on_disk =
    match Runtime_config_file.load_file_result config_path with
    | Error _ -> None
    | Ok text ->
      (match Otoml.Parser.from_string_result text with
       | Ok previous -> printed previous
       | Error _ -> None)
  in
  Option.equal String.equal on_disk (printed toml)
;;

(* A save must not change [skills] into a table no Skill loads from. One that
   leaves it as the file on disk has it is not judged on it, so a table that is
   already broken does not block a credential save or the end of setup. The
   server says at boot that it is broken. *)
let validate_skill_change ~config_path ~called content =
  match Skill_source_config.validate_text content with
  | Ok () -> Ok ()
  | Error diagnostics ->
    let is_left_alone =
      match Otoml.Parser.from_string_result content with
      | Ok toml -> has_table_of_disk ~config_path Runtime.skills_table toml
      | Error _ -> false
    in
    if is_left_alone
    then Ok ()
    else Error (Skill_source_config.rejection_message ~config_path:called diagnostics)
;;

let exact_slot_body_deadline_gaps_of_validated
    ((loaded : Runtime_config_load.materialized_config), exact_output_lane_decls)
  =
  Runtime_config_load.exact_slot_body_deadline_gaps_of loaded.Runtime_config_load.runtimes exact_output_lane_decls
;;

(* Boot reports missing deadlines as degraded. A save refuses only gaps it
   adds, so a gap already on disk does not block unrelated edits. When the
   file cannot be read or validated, each gap in the new text counts. *)
let validate_exact_slot_body_deadline_change ~config_path ~validated =
  let on_disk_gaps =
    match Runtime_config_file.load_file_result config_path with
    | Error _ -> []
    | Ok text ->
      (match parse_and_validate_config_text ~config_path text with
       | Ok previous -> exact_slot_body_deadline_gaps_of_validated previous
       | Error _ -> [])
  in
  match
    List.filter
      (fun gap -> not (List.exists (Runtime_config_load.same_exact_slot_body_deadline_gap gap) on_disk_gaps))
      (exact_slot_body_deadline_gaps_of_validated validated)
  with
  | [] -> Ok ()
  | added -> Error (Exact_slot_body_deadlines_absent added)
;;

type key_files =
  | Are_here
  | May_follow

(* A file on disk that cannot be read or parsed calls no account. *)
let account_faults_on_disk ~config_path () =
  match Runtime_config_file.load_file_result config_path with
  | Error _ -> []
  | Ok text ->
    (match Runtime_toml.parse_string text with
     | Error _ -> []
     | Ok (config : Runtime_schema.config) ->
       let runtimes, _ = partition_bindings config config.bindings in
       Runtime_account_admission.faults config runtimes)
;;

(* An account at fault that the file on disk calls already is not this save's
   fault: the server goes past it before the save as after it. One the save
   turns on, or puts into an order for the first time, is. *)
let validate_account_change
    ~config_path
    ~key_files
    ~validated:((loaded : Runtime_config_load.materialized_config), _)
  =
  let is_refused ({ fault; provider = _; called = _ } : Runtime_account_admission.at_fault) =
    match key_files, fault with
    | May_follow, Unread (Key_file Runtime_api_key_file.Key_missing) -> false
    | May_follow, (Unread (Key_file (Runtime_api_key_file.Key_unreadable _) | Home_config _) | Address _)
    | Are_here, (Unread _ | Address _) -> true
  in
  match
    Runtime_account_admission.added
      ~on_disk:(account_faults_on_disk ~config_path)
      (List.filter is_refused loaded.Runtime_config_load.account_faults)
  with
  | [] -> Ok ()
  | _ :: _ as added ->
    Error (Accounts_unusable (List.map Runtime_account_admission.by_provider_id added))
;;

let config_on_disk ~config_path () =
  match Runtime_config_file.load_file_result config_path with
  | Error _ -> None
  | Ok text -> Runtime_toml.parse_string text |> Result.to_option
;;

(* Two names on disk that differ only in case stay, and the server runs on both.
   A save adds no other. *)
let validate_name_change ~config_path config =
  match Runtime_name_case.added ~on_disk:(config_on_disk ~config_path) config with
  | [] -> Ok ()
  | _ :: _ as added -> Error (Names_differ_only_in_case added)
;;

(* A line editor opens a [\[table\]] header where it finds none. When the
   file writes that table, or one above it, as an inline table or by dotted
   keys, the header defines the table a second time: TOML 1.0 forbids it and
   Otoml merges it, so the save would load here and fail every strict reader
   (#46981: [runtime = { ... }] and then [\[runtime.assignments\]]). Every
   writer of this file commits through here, so the text is judged once, as
   a strict reader would read it, before it replaces the file.

   A declaration already on disk does not block an unrelated save.
   A file on disk that cannot be read offers nothing to compare against, so
   every declaration in the new text counts as added. *)
let validate_table_redefinition_change ~config_path ~called content =
  let on_disk =
    match Runtime_config_file.load_file_result config_path with
    | Error _ -> []
    | Ok text ->
      (match Toml_table_redefinition.violations text with
       | Ok found -> found
       | Error (_ : Toml_table_redefinition.unreadable) -> [])
  in
  match Toml_table_redefinition.violations content with
  | Error unreadable ->
    Error
      (Printf.sprintf
         "runtime config save refused (%s): %s"
         called
         (Toml_table_redefinition.unreadable_to_string unreadable))
  | Ok found ->
    (match
       List.filter
         (fun declared ->
            not (List.exists (Toml_table_redefinition.same_violation declared) on_disk))
         found
     with
     | [] -> Ok ()
     | added ->
       Error
         (Printf.sprintf
            "runtime config save refused (%s): %s"
            called
            (String.concat "; " (List.map Toml_table_redefinition.to_string added))))
;;

type checked =
  | Loads of Runtime_config_load.materialized_config * Runtime_schema.exact_output_lane_decl list
  | No_model_yet

(* The models of a server of one's own are read once it is connected, so its
   account is there before the first order. A save that takes the models away
   is refused. *)
let stays_without_a_model ~config_path failure =
  failure = Runtime_config_error.No_model_yet
  && Option.fold ~none:false ~some:Runtime_schema.has_no_model_yet (config_on_disk ~config_path ())
;;

(* Preview and commit use the same save precondition. *)
let validate_save_text ~config_path ?(called = config_path) ?order_names ?(key_files = Are_here) content =
  let* () = Keeper_runtime_config.validate_turn_timeouts content in
  let* () = validate_skill_change ~config_path ~called content in
  let* config = parse ~called content in
  let said = to_diagnostic_text ~config_path:called in
  let* checked =
    match materialize ~config_path ?order_names config with
    | Ok (loaded, lanes) -> Ok (Loads (loaded, lanes))
    | Error failure when stays_without_a_model ~config_path failure -> Ok No_model_yet
    | Error failure -> Error (said failure)
  in
  let* () = validate_table_redefinition_change ~config_path ~called content in
  let+ () =
    (let* () = validate_name_change ~config_path config in
     match checked with
     | No_model_yet -> Ok ()
     | Loads (loaded, lanes) ->
       let validated = loaded, lanes in
       let* () = validate_account_change ~config_path ~key_files ~validated in
       validate_exact_slot_body_deadline_change ~config_path ~validated)
    |> Result.map_error said
  in
  checked
;;
