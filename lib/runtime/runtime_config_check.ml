open Runtime_config_projection
open Runtime_schema
open Runtime_config_error
open Runtime_instance
open Runtime_config_text
open Result.Syntax

(* runtime.toml tables this module reads or edits, spelled once (#39539). *)
let fusion_table = Runtime_toml_namespace.(key Fusion)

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

(* The runtime half of the save precondition: TOML parse, config
   materialization, and dispatch-cap validation, with no write and no
   [set_loaded]. [validate_save_text] adds the [skills] and [fusion] halves.
   [called] is what a refusal calls the file, here and in the checks of a save:
   an answer over HTTP holds no path of this computer. *)
let parse_and_validate_config_text ~config_path ?(called = config_path) ?order_names content =
  let* cfg =
    Runtime_toml.parse_string content
    |> Result.map_error (fun errs ->
      Printf.sprintf
        "runtime config parse failed (%s): %s"
        called
        (Runtime_config_file.runtime_parse_errors_to_string errs))
  in
  Runtime_config_load.materialize_config
    ~purpose:(Runtime_config_load.Save { on_disk = judged_orders_on_disk ?order_names ~config_path })
    cfg
  |> Result.map_error (to_diagnostic_text ~config_path:called)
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

(* A save must not change [fusion] into a table Fusion cannot load: one bad
   save refuses every Fusion run until someone edits the file by hand. A save
   that leaves [fusion] as the file on disk has it is not judged on it, so a
   table that is already broken does not block a keeper purge or a credential
   save. A file on disk that cannot be read or parsed counts as having no
   [fusion], so any [fusion] in the new text is checked. *)
let validate_fusion_change ~config_path content =
  let* toml =
    Result.map_error
      (fun detail -> "runtime config parse failed: " ^ detail)
      (Otoml.Parser.from_string_result content)
  in
  if has_table_of_disk ~config_path fusion_table toml
  then Ok ()
  else (
    match Fusion_config.of_toml toml with
    | Ok _ -> Ok ()
    | Error errors ->
      Error
        ("fusion config invalid: "
         ^ String.concat "; " (List.map Fusion_config.config_error_message errors)))
;;

let order_names_of ((loaded : Runtime_config_load.materialized_config), _) =
  Runtime_schema.order_names loaded.Runtime_config_load.source_config.orders
;;

(* Two seats are the same seat when a run would read them the same: same
   preset, same kind, same trimmed route. *)
let same_seat (preset, seat, route) (preset', seat', route') =
  String.equal preset preset'
  && Fusion_policy.equal_seat_kind seat seat'
  && String.equal (String.trim route) (String.trim route')
;;

(* The Fusion seats of [toml] on a name that is none of [orders], each once. *)
let unknown_fusion_seats ~orders toml =
  let add found ((_, _, route) as seat) =
    if List.mem (String.trim route) orders || List.exists (same_seat seat) found
    then found
    else seat :: found
  in
  Fusion_config.seat_routes_of_toml toml
  |> Result.map (fun seats -> List.rev (List.fold_left add [] seats))
;;

let unknown_seat_to_string ~orders (preset, seat, route) =
  Printf.sprintf
    "%s: %s"
    (route_reference_to_string (Fusion_seat { preset; seat }))
    (no_order ~orders route)
;;

let fusion_seats_on_no_order content =
  let* toml = lane_edit_toml content in
  let* (config : Runtime_schema.config) =
    Runtime_toml.parse_string content |> Result.map_error Runtime_config_file.runtime_parse_errors_to_string
  in
  let orders = Runtime_schema.order_names config.orders in
  unknown_fusion_seats ~orders toml
  |> Result.map (List.map (unknown_seat_to_string ~orders))
  |> Result.map_error Fusion_config.config_error_message
;;

(* A save must not leave a Fusion seat on a name no order has: every run of that
   preset would fail there with [unknown_route]. Seats are checked whether or
   not [fusion] is enabled. Every writer meets the seats here -- the models
   screen, the raw endpoint -- so removing [\[runtime.orders.<id>\]] by hand is
   refused the same as through the screen.

   A seat that already did not resolve in the file on disk is not judged, the
   way [validate_fusion_change] leaves an unchanged [fusion] alone, so a broken
   seat does not block an unrelated save. Seats are matched by [same_seat],
   so re-spacing a broken route is not a new break. The file on disk is read
   only when the new text has a seat that does not resolve; a file that cannot
   be read or does not load counts as resolving nothing, so every such seat is
   judged.

   Seats that cannot be read (a value of the wrong TOML type) pass here, and
   that is not a gap: [Fusion_config.of_toml] reads every value the seat
   reader does, so [validate_fusion_change] has already refused such a
   [fusion] if this save changes it, and an unchanged one is the table on
   disk. *)
let validate_fusion_seats ~config_path ~validated content =
  let* toml =
    Result.map_error
      (fun detail -> "runtime config parse failed: " ^ detail)
      (Otoml.Parser.from_string_result content)
  in
  let orders = order_names_of validated in
  match unknown_fusion_seats ~orders toml with
  | Error _ | Ok [] -> Ok ()
  | Ok unresolved ->
    let on_disk =
      match Runtime_config_file.load_file_result config_path with
      | Error _ -> []
      | Ok text ->
        (match
           ( Otoml.Parser.from_string_result text
           , parse_and_validate_config_text ~config_path text )
         with
         | Ok previous_toml, Ok previous ->
           Result.value
             (unknown_fusion_seats ~orders:(order_names_of previous) previous_toml)
             ~default:[]
         | Error _, _ | _, Error _ -> [])
    in
    (match List.filter (fun seat -> not (List.exists (same_seat seat) on_disk)) unresolved with
     | [] -> Ok ()
     | _ :: _ as newly ->
       Error (String.concat "; " (List.map (unknown_seat_to_string ~orders) newly)))
;;

(* The save precondition, shared by the writer and the preview endpoint, so a
   [can_save] preview cannot diverge from what [commit_runtime_config_text]
   enforces. Boot does not come through here: it loads through
   [load_file], and a broken [fusion] must not stop every Keeper turn
   with it; Fusion reports its own section per call. *)
let exact_slot_body_deadline_gaps_of_validated
    ((loaded : Runtime_config_load.materialized_config), exact_output_lane_decls)
  =
  Runtime_config_load.exact_slot_body_deadline_gaps_of loaded.Runtime_config_load.runtimes exact_output_lane_decls
;;

(* Rule 3 at save judges the change, as [validate_fusion_change] does: a gap
   the file on disk already has does not block a keeper assignment, a
   default-runtime change or a setup commit, because boot already keeps it as
   degraded and says so. Only a gap this text adds -- a (lane, slot,
   provider) the on-disk text does not have -- is refused, so an operator
   editing lanes is told before the write rather than after the next
   restart. A file on disk that cannot be read or does not validate offers
   nothing to compare against, so every gap in the new text counts as added,
   the same way [validate_fusion_change] judges a fusion table whose
   previous text it cannot read. *)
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

(* Two names on disk that differ only in case stay, and the server runs on both.
   A save adds no other. *)
let validate_name_change ~config_path ~validated:((loaded : Runtime_config_load.materialized_config), _) =
  let on_disk () =
    match Runtime_config_file.load_file_result config_path with
    | Error _ -> None
    | Ok text -> Runtime_toml.parse_string text |> Result.to_option
  in
  match Runtime_name_case.added ~on_disk loaded.Runtime_config_load.source_config with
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

   The change is judged, as rule 3 above does: a declaration the file on
   disk already has is the operator's and does not block an unrelated save.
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

let validate_save_text ~config_path ?(called = config_path) ?order_names ?(key_files = Are_here) content =
  let* () = Keeper_runtime_config.validate_turn_timeouts content in
  let* () = validate_skill_change ~config_path ~called content in
  let* validated = parse_and_validate_config_text ~config_path ~called ?order_names content in
  let* () = validate_table_redefinition_change ~config_path ~called content in
  let* () =
    (let* () = validate_name_change ~config_path ~validated in
     let* () = validate_account_change ~config_path ~key_files ~validated in
     validate_exact_slot_body_deadline_change ~config_path ~validated)
    |> Result.map_error (to_diagnostic_text ~config_path:called)
  in
  let* () = validate_fusion_change ~config_path content in
  let* () = validate_fusion_seats ~config_path ~validated content in
  Ok validated
;;
