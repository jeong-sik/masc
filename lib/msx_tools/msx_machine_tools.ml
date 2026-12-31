(** MSX lane tools (turn-based only).

    [masc_msx_load] plugs a game into the workspace machine — a cartridge ROM
    or a raw .dsk floppy image (same [cart] argument; a name ending in .dsk
    goes to the drive, anything else to the slot) — [masc_msx_screen] reads
    the machine, [masc_msx_press] and [masc_msx_step] move its time,
    [masc_msx_eject] ends it. The machine is {!Msx_lane}'s: one per
    workspace, in this process, shared by every caller. The observation is
    text first — mode, name table, sprite table — because a keeper without a
    vision runtime cannot read pixels. *)

open Tool_args

(* Argument and pre-effect lane failures are refusals. [Effect_unknown]
   remains a runtime failure with unknown effect disposition. Left
   undeclared, a failure reads as effect-outcome-unknown and ends the
   Keeper's turn instead of handing it back: "no MSX machine is loaded" after a server restart failed the whole
   request, when the Keeper only needed to restore and go on. *)
let refuse ~class_ ~tool_name ~start_time message =
  Tool_result.make_err ~tool_name ~class_ ~start_time
    ~effect_disposition:Tool_result.Proven_pre_effect message
;;

let reject ~tool_name ~start_time message =
  refuse ~class_:Tool_result.Workflow_rejection ~tool_name ~start_time message
;;

(* Sprites ride an observation only when asked for: keepers play by the
   screen, and the attribute table (32 slots, ~60 bytes each) was dead weight
   in every bitmap-mode observation — 2 calls of peek against 204 screens in
   a day (2026-09-09 system log) showed nobody reads RAM state through it
   either. [~sprites] opts one call in. *)
let observation_fields ?(sprites = false) (o : Msx_lane.observation) =
  let sprite (s : Msx_lane.sprite) : Yojson.Safe.t =
    `Assoc
      [ ("index", `Int s.index)
      ; ("x", `Int s.x)
      ; ("y", `Int s.y)
      ; ("pattern", `Int s.pattern)
      ; ("color", `Int s.color)
      ]
  in
  [ ("frame", `Int o.frame)
  ; ("mode", `String (Msx_lane.display_mode_to_string o.mode))
  ; ("pc", `String (Printf.sprintf "%04x" o.pc))
  ; ("halted", `Bool o.halted)
  ; ("cartridge", match o.cartridge with Some c -> `String c | None -> `Null)
  ; ("disk", match o.disk with Some d -> `String d | None -> `Null)
  ; ( "sound_cartridge"
    , match o.sound_cartridge with
      | Some c -> `String (Msx_lane.sound_cartridge_to_string c)
      | None -> `Null )
  ; ("screen_text", `String o.screen_text)
  ; ("screen_view", `String o.screen_view)
  ; ("tiles", `List (List.map (fun row -> `String row) o.tiles))
  ]
  @ (if sprites then [ ("sprites", `List (List.map sprite o.sprites)) ] else [])
;;

(* The calls that move the machine's time declare it. The keeper's input-axis
   repeat guard drops the output fingerprint to catch a clock,
   and five [masc_msx_step {frames: 300}] in a row -- 25 seconds of play --
   have a clock's shape on that axis: identical input, a different result
   every time. Every game turn of one keeper ended in that yield on
   2026-09-14, its reply deferred each time. [Progress] beside the
   observation says the frames were run; a read ([masc_msx_screen]) declares
   nothing, so polling a screen five times still yields. *)
let moved_the_machine = Tool_outcome_declaration.to_metadata Tool_outcome_declaration.Progress

let of_lane ?(extra = []) ?sprites ?metadata ~tool_name ~start_time
    (result : (Msx_lane.observation, Msx_lane.error) result) =
  match result with
  | Ok o ->
    Tool_result.make_ok ~tool_name ~start_time
      ~data:(`Assoc (observation_fields ?sprites o @ extra))
      ?metadata
      ()
  | Error ((Msx_lane.Activity_disabled | Msx_lane.Activity_unobserved) as e) ->
    let code = match e with
      | Msx_lane.Activity_disabled -> "activity_disabled"
      | Msx_lane.Activity_unobserved | Msx_lane.No_machine | Msx_lane.Invalid_request _
      | Msx_lane.Effect_unknown _ | Msx_lane.Unreadable _
      | Msx_lane.Dependency_unavailable _ | Msx_lane.No_room _ -> "activity_unobserved" in
    reject ~tool_name ~start_time (Msx_lane.error_to_string e)
    |> Tool_result.with_metadata (`Assoc ["io.github.jeong-sik/masc.machine.errorCode", `String code])
  | Error (Msx_lane.No_machine as e) ->
    (* A typed marker: a caller that treats an absent machine as an empty
       observation (the spectator tick) must not read the message text. *)
    reject ~tool_name ~start_time (Msx_lane.error_to_string e)
    |> Tool_result.with_metadata
         (`Assoc ["io.github.jeong-sik/masc.machine.errorCode", `String "no_machine"])
  | Error ((Msx_lane.Invalid_request _ | Msx_lane.No_room (Machine_checkpoint.Full _)) as e) ->
    reject ~tool_name ~start_time (Msx_lane.error_to_string e)
  | Error (Msx_lane.No_room (Machine_checkpoint.Uncounted _) as e) ->
    refuse ~class_:Tool_result.Runtime_failure ~tool_name ~start_time
      (Msx_lane.error_to_string e)
  | Error (Msx_lane.Effect_unknown message) ->
    Tool_result.make_err ~tool_name ~class_:Tool_result.Runtime_failure ~start_time message
  | Error (Msx_lane.Unreadable _ as e) ->
    refuse ~class_:Tool_result.Runtime_failure ~tool_name ~start_time
      (Msx_lane.error_to_string e)
  | Error (Msx_lane.Dependency_unavailable _ as e) ->
    refuse ~class_:Tool_result.Dependency_unavailable ~tool_name ~start_time
      (Msx_lane.error_to_string e)
;;

(* The lane's files live under <.masc>/msx of the worker's own base path:
   the ledger, and what an operator puts there by hand — bios/ with the
   C-BIOS triple (and MSX-MUSIC's ROM and the FM-PAC's BIOS when the operator
   has them), carts/ with game images, and openMSX's software database
   ([Msx_lane.rom_db_file]) to pick their mappers. Names in [cart] resolve in
   carts/, so a Keeper never needs a host path. *)
let msx_dir ~base_path = Filename.concat (Common.masc_dir_from_base_path ~base_path) Common.msx_dirname
let carts_dir ~base_path = Filename.concat (msx_dir ~base_path) "carts"
let bios_dir ~base_path = Filename.concat (msx_dir ~base_path) "bios"

(* A named checkpoint slot is the file <slot>.json under saves/. *)
let saves_dir ~base_path = Filename.concat (msx_dir ~base_path) "saves"
let slot_file_suffix = ".json"
let slot_path ~base_path slot = Filename.concat (saves_dir ~base_path) (slot ^ slot_file_suffix)

(* The names of the regular files in carts/. A missing directory is an empty
   inventory (a fresh volume has none); a directory that exists and will not
   list is an error, so a caller never reads "unreadable" as "nothing there".
   An entry that cannot be inspected, such as a dangling symlink, is not a
   cartridge and is skipped. *)
let carts_available ~base_path =
  let dir = carts_dir ~base_path in
  let is_regular name =
    match Unix.stat (Filename.concat dir name) with
    | stats -> stats.Unix.st_kind = Unix.S_REG
    | exception Unix.Unix_error _ -> false
  in
  if not (Sys.file_exists dir) then Ok []
  else
    match Sys.readdir dir with
    | exception Sys_error message -> Error message
    | entries ->
      Ok
        (Array.to_list entries
         |> List.filter (fun name -> (not (String.starts_with ~prefix:"." name)) && is_regular name)
         |> List.sort String.compare)
;;

(* Where the C-BIOS directory came from, so the load and the report both
   read the decision instead of comparing a path against "". *)
type bios_source =
  | Argument of string (* the caller's roms_dir *)
  | Env of string (* MSX_ROMS through the config floor *)
  | Inventory of string (* .masc/msx/bios/ holding the main ROM *)
  | None_available (* no source names a BIOS; a load that needs one is refused *)

(* roms_dir argument, then MSX_ROMS, then the bios/ inventory when it holds
   the main ROM, else no source at all. *)
let resolve_roms_dir ~base_path args =
  match String.trim (get_string args "roms_dir" "") with
  | "" -> (
    (* Through the config floor, so a deployment can name the ROM directory in
       runtime.toml the way it names everything else. [Sys.getenv_opt] reads
       only what the parent process exported. *)
    match Env_config_core.raw_value_opt "MSX_ROMS" with
    | Some dir when dir <> "" -> Env dir
    | Some _ | None ->
      let dir = bios_dir ~base_path in
      if Sys.file_exists (Filename.concat dir Msx_lane.main_rom_file) then Inventory dir
      else None_available)
  | dir -> Argument dir
;;

let path_is_within ~root candidate =
  let root_prefix =
    if String.ends_with ~suffix:"/" root then root else root ^ "/"
  in
  String.equal candidate root || String.starts_with ~prefix:root_prefix candidate
;;

let authorized_argument_roms_dir ~base_path dir =
  match Unix.realpath dir with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
    (* The caller named a directory that names nothing. That is the argument,
       not the machine: [Invalid_request] keeps [Unreadable] for a path that
       resolved and then could not be read. [ENOTDIR] belongs here too -- a
       regular file somewhere along the path makes the last component name
       nothing as well. *)
    Error
      (Msx_lane.Invalid_request
         (Printf.sprintf "roms_dir %s does not exist" dir))
  | exception Unix.Unix_error (error, _, _) ->
    Error
      (Msx_lane.Unreadable
         (Printf.sprintf "roms_dir %s cannot be resolved: %s" dir
            (Unix.error_message error)))
  | real_dir ->
    let in_base =
      match Unix.realpath base_path with
      | real_base -> path_is_within ~root:real_base real_dir
      | exception Unix.Unix_error _ -> false
    in
    let matches_env =
      match Env_config_core.raw_value_opt "MSX_ROMS" with
      | Some env_dir when env_dir <> "" ->
        (match Unix.realpath env_dir with
         | real_env -> String.equal real_dir real_env
         | exception Unix.Unix_error _ -> false)
      | Some _ | None -> false
    in
    if not (in_base || matches_env) then
      (* The caller named this path and it does not sit where a request may
         name one: [Invalid_request], not [Unreadable]. The type's contract
         says a path the caller supplied is an invalid request, and the
         difference is what a caller sees -- a workflow rejection it can fix
         by naming a path inside the workspace, not a runtime failure that
         reads as the machine breaking. *)
      Error
        (Msx_lane.Invalid_request
           (Printf.sprintf
              "roms_dir %s is outside workspace %s and configured MSX_ROMS"
              dir base_path))
    else
      (* Every file the lane reads from the directory, the optional
         MSX-MUSIC ROM and FM-PAC BIOS included: a link out of it is refused
         whichever one it is. *)
      let symlink_escape =
        List.find_opt
          (fun name ->
             match Unix.lstat (Filename.concat real_dir name) with
             | st -> st.Unix.st_kind = Unix.S_LNK
             | exception Unix.Unix_error _ -> false)
          Msx_lane.bios_file_names
      in
      (match symlink_escape with
       | Some name ->
         Error
           (Msx_lane.Invalid_request
              (Printf.sprintf "refusing symlinked BIOS ROM %s in %s" name dir))
       | None -> Ok real_dir)
;;

(* The BIOS the source names, read whole: [Absent] only when no source names
   one. A source that names a directory missing a ROM is an error naming the
   file, never a downgrade to no BIOS. *)
let bios_of_source ~base_path = function
  | Argument dir | Inventory dir ->
    Result.bind (authorized_argument_roms_dir ~base_path dir) (fun safe_dir ->
      Result.map (fun roms -> Msx_lane.Present roms) (Msx_lane.read_bios ~dir:safe_dir))
  | Env dir ->
    Result.map (fun roms -> Msx_lane.Present roms) (Msx_lane.read_bios ~dir)
  | None_available -> Ok Msx_lane.Absent
;;

(* A cart is a name in carts/, with or without .rom/.dsk. It is never a path:
   the worker's filesystem holds more than game media, and a name that cannot
   leave carts/ leaves no traversal to reason about. Only a regular file is a
   cartridge; a directory, or a link that points nowhere, is not. *)
let is_inventory_name name =
  name <> ""
  && (not (String.starts_with ~prefix:"." name))
  && not (String.exists (function '/' | '\000' -> true | _ -> false) name)
;;

let authorized_external_media_target real_target =
  let matches env_name =
    match Sys.getenv_opt env_name with
    | Some p when p <> "" ->
      (match Unix.realpath p with
       | real_env -> String.equal real_target real_env
       | exception Unix.Unix_error _ -> false)
    | Some _ | None -> false
  in
  matches "MSX_DISK" || matches "MSX_CART"
;;

let resolve_cart ~base_path name =
  let trimmed = String.trim name in
  if not (is_inventory_name trimmed) then
    Error
      (Printf.sprintf
         "cart %S is not an inventory name: pass a file name from masc_msx_meta \
          include_inventory=true, not a path"
         trimmed)
  else begin
    let dir = carts_dir ~base_path in
    let candidates =
      [ trimmed; trimmed ^ ".rom"; trimmed ^ ".ROM"; trimmed ^ ".dsk"; trimmed ^ ".DSK" ]
    in
    let is_contained_regular_file candidate =
      let full = Filename.concat dir candidate in
      match Unix.stat full, Unix.realpath full with
      | stats, real_target when stats.Unix.st_kind = Unix.S_REG ->
        let in_base =
          match Unix.realpath base_path with
          | real_base -> path_is_within ~root:real_base real_target
          | exception Unix.Unix_error _ -> false
        in
        in_base || authorized_external_media_target real_target
      | _ -> false
      | exception Unix.Unix_error _ -> false
    in
    match List.find_opt is_contained_regular_file candidates with
    | Some c -> Ok (Filename.concat dir c)
    | None ->
      Error
        (match carts_available ~base_path with
         | Ok [] ->
           Printf.sprintf
             "unknown cartridge %S and the inventory %s is empty: an operator puts ROM or \
              .dsk images in the Add-on volume"
             trimmed dir
         | Ok names ->
           Printf.sprintf "unknown cartridge %S; available: %s" trimmed
             (String.concat ", " names)
         | Error message ->
           Printf.sprintf "unknown cartridge %S and the inventory %s cannot be listed: %s"
             trimmed dir message)
  end
;;

(* Case-insensitive .dsk — the extension picks the drive over the slot. *)
let is_dsk_path path = String.ends_with ~suffix:".dsk" (String.lowercase_ascii path)
;;

(* The board hears about a change of medium, not about a load or a restore: a
   keeper that reloads the disk already in the drive says nothing, and every
   post is a board_signal to the whole fleet. A restore that puts another game
   on the screen says so as a load does. The decision reads only the
   transition the lane captured under its lock, so two calls that serialised
   there announce the medium once between them. A bare machine announces
   nothing. *)
let arcade_announcement ~agent_name
    ({ Msx_lane.before; after } : Msx_lane.transition) =
  Msx_play_laws.announced Msx_lane.same_medium before after
  |> Option.map (fun medium ->
       let name, kind =
         match medium with
         | Msx_lane.Disk name -> (name, "디스크")
         | Msx_lane.Cartridge name -> (name, "카트리지")
       in
       Printf.sprintf
         "%s 님이 %s (%s)를 아케이드에 올렸습니다 — MSX 화면에서 관전하세요"
         agent_name name kind)
;;

let cartridge_mapper_json : Msx_lane.cartridge_mapper option -> Yojson.Safe.t = function
  | None -> `Null
  | Some { Msx_lane.mapper; source } ->
    let source =
      match source with
      | Msx_lane.Database -> [ ("source", `String "database") ]
      | Msx_lane.Guess reason ->
        ("source", `String "guess")
        ::
        (match reason with
         | Msx_lane.No_database -> [ ("reason", `String "no_database") ]
         | Msx_lane.Not_listed -> [ ("reason", `String "not_listed") ]
         | Msx_lane.Listed_without_type -> [ ("reason", `String "listed_without_type") ]
         | Msx_lane.Not_emulated name ->
           [ ("reason", `String "not_emulated"); ("database_type", `String name) ])
    in
    `Assoc (("name", `String mapper) :: source)
;;

let handle_load ?(after_load = fun () -> ()) ~relay ~tool_name
    ~start_time ~base_path ~agent_name args =
  let media =
    match get_string_opt args "cart" with
    | Some n when String.trim n <> "" -> Some (resolve_cart ~base_path n)
    | Some _ | None -> None
  in
  (* A rejected boot keeps the previous machine and carries no transition,
     so it has nothing to announce. *)
  let relayed (loaded : (Msx_lane.loaded, Msx_lane.error) result) =
    (match loaded with
     | Ok { Msx_lane.transition; _ } ->
       (* The machine is already replaced. Publish its Lane activity before the
          Board call, which may yield or be cancelled by the HTTP caller. *)
       after_load ();
       Option.iter (relay ~author:agent_name)
         (arcade_announcement ~agent_name transition)
     | Error _ -> ());
    loaded
  in
  (* The lane names the ROM it lacks; this adds where an operator puts it.
     With no source at all, the C-BIOS can come from any of three places.
     With a source, the BIOS is there and the folder it named lacks the
     FM-PAC's BIOS. *)
  let explain_missing_bios source = function
    | Error (Msx_lane.Dependency_unavailable message) ->
      let where =
        match source with
        | None_available ->
          Printf.sprintf "Pass roms_dir, set MSX_ROMS, or put them in %s" (bios_dir ~base_path)
        | Argument dir | Env dir | Inventory dir -> Printf.sprintf "Put it in %s" dir
      in
      Error (Msx_lane.Dependency_unavailable (Printf.sprintf "%s. %s" message where))
    | Ok _ | Error ( Msx_lane.Activity_disabled | Msx_lane.Activity_unobserved
                   | Msx_lane.No_machine | Msx_lane.Invalid_request _
                   | Msx_lane.Effect_unknown _ | Msx_lane.Unreadable _
                   | Msx_lane.No_room _ ) as other -> other
  in
  let boot ~sound_cartridge image =
    let source = resolve_roms_dir ~base_path args in
    let rom_db =
      match image with
      | Msx_lane.Cartridge_file _ -> Msx_lane.read_rom_db ~dir:(msx_dir ~base_path)
      | Msx_lane.Disk_file _ -> Ok None
    in
    match bios_of_source ~base_path source, rom_db with
    | Error e, _ | _, Error e -> of_lane ~tool_name ~start_time (Error e)
    | Ok bios, Ok rom_db ->
      (match
         relayed
           (explain_missing_bios source
              (Msx_lane.load ~ledger_dir:(msx_dir ~base_path) ~bios ~rom_db ~image
                 ~sound_cartridge))
       with
       | Error e -> of_lane ~tool_name ~start_time (Error e)
       | Ok { Msx_lane.observation; cartridge_mapper; transition = _ } ->
         of_lane ~tool_name ~start_time
           ~extra:[ ("cartridge_mapper", cartridge_mapper_json cartridge_mapper) ]
           (Ok observation))
  in
  (* The closed choice goes past this point; the text stops here. *)
  let sound_cartridge =
    match get_string_opt args "sound_cartridge" with
    | None -> Ok None
    | Some name -> Result.map Option.some (Msx_lane.sound_cartridge_of_string name)
  in
  match media, sound_cartridge with
  | Some (Error message), _ | _, Error message -> reject ~tool_name ~start_time message
  | Some (Ok path), Ok sound_cartridge when is_dsk_path path ->
    boot ~sound_cartridge (Msx_lane.Disk_file path)
  | Some (Ok path), Ok sound_cartridge -> boot ~sound_cartridge (Msx_lane.Cartridge_file path)
  | None, Ok _ ->
    (* A load replaces the running machine and truncates its input ledger, so
       it never runs without something to load. The inventory is read through
       masc_msx_meta, which changes nothing. *)
    reject ~tool_name ~start_time
      "cart is required: loading replaces the running machine. List the inventory with \
       masc_msx_meta include_inventory=true and pass one of those names."
;;

let handle_eject ~relay ~tool_name ~start_time ~agent_name _args =
  match Msx_lane.eject () with
  | Ok () ->
    relay ~author:agent_name
      (Printf.sprintf "%s 님이 게임을 꺼냈습니다" agent_name);
    Tool_result.make_ok ~tool_name ~start_time ~data:(`Assoc [ ("ejected", `Bool true) ]) ()
  | Error e -> reject ~tool_name ~start_time (Msx_lane.error_to_string e)
;;

(* RAM introspection handlers. Read-only, so no board relay and no agent
   identity: anyone may look, nobody may write.
   Addresses arrive as hex strings ("e000", "0xE000") because that is how
   memory is talked about; digits alone are hex too ({!Msx_lane.Address}).
   They leave in the same notation, four hex digits, so an address read from
   a result goes back into peek unchanged. *)
let handle_peek ~tool_name ~start_time args =
  match Msx_lane.Address.parse (get_string args "address" "") with
  | Error message -> reject ~tool_name ~start_time message
  | Ok address ->
    (match Msx_lane.peek ~address ~length:(Tool_defaults.read get_int args Tool_defaults.Masc_msx_peek.length) with
     | Ok hex ->
       Tool_result.make_ok ~tool_name ~start_time
         ~data:
           (`Assoc
             [ ("address", `String (Msx_lane.Address.to_hex address)); ("hex", `String hex) ])
         ()
     | Error e -> reject ~tool_name ~start_time (Msx_lane.error_to_string e))
;;

let handle_ram_diff ~tool_name ~start_time () =
  match Msx_lane.ram_diff () with
  | Ok (d : Msx_lane.ram_diff) ->
    Tool_result.make_ok ~tool_name ~start_time
      ~data:(`Assoc
        [ ( "changes"
          , `List
              (List.map
                 (fun (c : Msx_lane.ram_change) ->
                   `Assoc
                     [ ("address", `String (Msx_lane.Address.to_hex c.address))
                     ; ("length", `Int c.length)
                     ; ("from", `String c.from_hex)
                     ; ("to", `String c.to_hex)
                     ])
                 d.changes) )
        ; ("truncated", `Bool d.truncated)
        ; ("changed_bytes", `Int d.changed_bytes)
        ]) ()
  | Error e -> reject ~tool_name ~start_time (Msx_lane.error_to_string e)
;;

let handle_screen ~tool_name ~start_time args =
  of_lane ~tool_name ~start_time
    ~sprites:(Tool_defaults.read get_bool args Tool_defaults.Masc_msx_screen.sprites)
    (Msx_lane.screen ())
;;

let handle_step ~tool_name ~start_time args =
  of_lane ~tool_name ~start_time ~metadata:moved_the_machine
    (Msx_lane.step ~frames:(Tool_defaults.read get_int args Tool_defaults.Masc_msx_step.frames))
;;

let of_screen_change ~tool_name ~start_time observation (r : Msx_lane.Screen_change.report) =
  (* A return to the starting frame is still a poll for the repeat guard.
     The sampled excursion remains visible to the caller. *)
  let module D = Tool_defaults.Masc_msx_step_until_change in
  of_lane ~tool_name ~start_time
    ?metadata:(if r.changed then Some moved_the_machine else None)
    ~extra:
      [ ("frames_run", `Int r.frames_run)
      ; ("samples", `Int r.samples)
      ; ("changed", `Bool r.changed)
      ; ("saw_change", `Bool r.saw_change)
      ; ("differing_cells", match r.differing_cells with Some n -> `Int n | None -> `Null)
      ; ("stable", `Bool r.stable)
      ; ("stable_run", `Int r.stable_run)
      ; (D.sample_interval_frames.key, `Int r.policy.sample_interval_frames)
      ; (D.stable_samples.key, `Int r.policy.stable_samples)
      ; (D.cell_threshold.key, `Int r.policy.cell_threshold)
      ]
    (Ok observation)
;;

(* Even a direct worker dispatch must not advance the machine on malformed
   arguments. Omission alone selects the declared default. *)
let settle_parameters args =
  let module D = Tool_defaults.Masc_msx_step_until_change in
  let read (field : int Tool_defaults.field) =
    let invalid = Error (field.key ^ " must be one integer") in
    match args with
    | `Assoc fields ->
      (match List.filter (fun (key, _) -> String.equal field.key key) fields with
       | [] -> Ok field.default
       | [_, `Int n] -> Ok n
       | _ -> invalid)
    | _ -> invalid
  in
  let ( let* ) = Result.bind in
  let* max_frames = read D.max_frames in
  let* sample_interval_frames = read D.sample_interval_frames in
  let* stable_samples = read D.stable_samples in
  let* cell_threshold = read D.cell_threshold in
  let config : Msx_lane.Screen_change.config =
    { sample_interval_frames; stable_samples; cell_threshold }
  in
  Ok (max_frames, config)
;;

let handle_step_until_change ~tool_name ~start_time args =
  match settle_parameters args with
  | Error message -> reject ~tool_name ~start_time message
  | Ok (max_frames, config) ->
    match Msx_lane.step_until_change ~config ~max_frames with
    | Ok (observation, r) -> of_screen_change ~tool_name ~start_time observation r
    | Error e -> of_lane ~tool_name ~start_time (Error e)
;;

let handle_press ~tool_name ~start_time ~who args =
  let names = get_string_list args "keys" in
  let rec parse acc = function
    | [] -> Ok (List.rev acc)
    | n :: rest -> (
      match Msx_lane.key_of_string n with
      | Ok k -> parse (k :: acc) rest
      | Error message -> Error message)
  in
  match parse [] names with
  | Error message -> reject ~tool_name ~start_time message
  | Ok keys ->
    of_lane ~tool_name ~start_time ~metadata:moved_the_machine
      (Msx_lane.press ~who ~keys
         ~hold_frames:(Tool_defaults.read get_int args Tool_defaults.Masc_msx_press.hold_frames)
         ~step_frames:(Tool_defaults.read get_int args Tool_defaults.Masc_msx_press.frames)
         ~sequence:(Tool_defaults.read get_bool args Tool_defaults.Masc_msx_press.sequence))
;;

(* Checkpoints use names within saves/, never caller-provided host paths. *)
let checkpoint_slot args =
  Result.map Machine_checkpoint.slot_to_string
    (Machine_checkpoint.slot_of_arguments ~default:Tool_defaults.Masc_msx_checkpoint_info.slot.default args)
;;

let run_checkpoint ~restore ~base_path ~slot_cap ~slot =
  let ledger_dir = msx_dir ~base_path in
  let path = slot_path ~base_path slot in
  if restore then Msx_lane.restore ~path ~ledger_dir else Msx_lane.save ~path ~cap:slot_cap

(* What a checkpoint call asks for. A save without a slot writes the scratch
   slot; like any name, it needs room under the cap only the first time. A
   restore without
   one must not pick a slot for the caller, because it replaces the machine
   every watcher shows; it lists the slots it could name, a page at a time,
   and restores nothing. cursor and limit page that list; beside a slot they
   would mean nothing, so that pair is refused.
   The arguments are read once here, so the handler cannot list and restore
   from two different readings of them. A save under the name a disk change
   writes is refused: the next change would replace it. *)
type checkpoint_call =
  | List_slots of Machine_checkpoint.listing
  | Slot of string

let checkpoint_call ~restore args =
  if restore then
    match
      Machine_checkpoint.restore_call_of_arguments ~machine:Machine_checkpoint.Msx
        ~restore_only:[] args
    with
    | Ok (Machine_checkpoint.List_slots listing) -> Ok (List_slots listing)
    | Ok (Machine_checkpoint.Restore slot) -> Ok (Slot (Machine_checkpoint.slot_to_string slot))
    | Error message -> Error message
  else
    match
      Machine_checkpoint.slot_of_arguments ~default:Tool_defaults.Masc_msx_save.slot.default args
    with
    | Error message -> Error message
    | Ok slot ->
      (match Msx_lane.callers_own slot with
       | Some named -> Ok (Slot (Machine_checkpoint.slot_to_string named))
       | None ->
         Error
           (Printf.sprintf
              "%s is written by each disk change, so a save cannot take it: save under another \
               name"
              (Machine_checkpoint.slot_to_string slot)))

(* One page of the slots a restore can name: the regular files under saves/
   whose name is a valid slot, newest first. Reads nothing from the files and
   touches no machine; a slot's contents are masc_msx_checkpoint_info's. A
   missing directory is an empty list (a fresh volume has none); a directory
   that exists and will not list is an error, so "unreadable" is never read
   as "nothing saved". *)
let saved_slots listing ~base_path =
  Machine_checkpoint.entries ~dir:(saves_dir ~base_path) ~suffix:slot_file_suffix
  |> Result.map (Machine_checkpoint.page listing)

let handle_checkpoint_list ~tool_name ~start_time ~base_path listing =
  match saved_slots listing ~base_path with
  | Error message ->
    refuse ~class_:Tool_result.Runtime_failure ~tool_name ~start_time
      ("the saved checkpoints cannot be listed: " ^ message)
  | Ok { Machine_checkpoint.rows; next } ->
    let row (e : Machine_checkpoint.entry) =
      `Assoc [ ("slot", `String (Machine_checkpoint.slot_to_string e.slot)) ]
    in
    let next_cursor =
      match next with
      | None -> []
      | Some position ->
        [ ( "next_cursor"
          , `String
              (Machine_checkpoint.cursor_of_position ~machine:Machine_checkpoint.Msx position) )
        ]
    in
    Tool_result.make_ok ~tool_name ~start_time
      ~data:(`Assoc (("checkpoints", `List (List.map row rows)) :: next_cursor))
      ()

(* The completion travels with the observation: the checkpoint's server-side
   receipt settles from these fields, and only the worker that ran the
   checkpoint knows its change mark. A save leaves the medium as it was, so
   only a restore has a game to announce. *)
let handle_checkpoint ~relay ~agent_name ~restore ~tool_name ~start_time ~base_path ~slot_cap
    args =
  match checkpoint_call ~restore args with
  | Error message -> reject ~tool_name ~start_time message
  | Ok (List_slots listing) -> handle_checkpoint_list ~tool_name ~start_time ~base_path listing
  | Ok (Slot slot) ->
    match run_checkpoint ~restore ~base_path ~slot_cap ~slot with
    | Ok (completed : Msx_lane.checkpoint_effect) ->
      Option.iter (relay ~author:agent_name)
        (arcade_announcement ~agent_name completed.transition);
      Tool_result.make_ok ~tool_name ~start_time
        ~data:(`Assoc (observation_fields completed.observation
               @ [ "slot", `String slot
                 ; "change_count", `Int completed.mark.Msx_lane.count
                 ; "incarnation", `String completed.mark.Msx_lane.incarnation
                 ; "checkpoint_sha256", `String completed.checkpoint_sha256 ]))
        ()
    | Error e ->
      of_lane ~tool_name ~start_time ~extra:["slot", `String slot] (Error e)
;;

(* masc_msx_delete — removes one saved slot, whatever its file holds, to
   make room under the cap a save past it names. No default slot: a delete
   names the one it removes. The backup of a disk change is the machine's own
   and is refused like a save to it. *)
let handle_delete ~tool_name ~start_time ~base_path args =
  match Machine_checkpoint.slot_to_remove_of_arguments args with
  | Error message -> reject ~tool_name ~start_time message
  | Ok slot ->
    (match Msx_lane.callers_own slot with
     | None ->
       reject ~tool_name ~start_time
         (Printf.sprintf
            "%s is written by each disk change, which keeps the machine from before it there, \
             so a delete cannot take it"
            (Machine_checkpoint.slot_to_string slot))
     | Some slot ->
       (match Msx_lane.delete ~dir:(saves_dir ~base_path) ~suffix:slot_file_suffix ~slot with
        | Ok () ->
          Tool_result.make_ok ~tool_name ~start_time
            ~data:(`Assoc [ ("deleted", `String (Machine_checkpoint.slot_to_string slot)) ])
            ()
        | Error (Machine_checkpoint.Nothing_saved _ as e) ->
          reject ~tool_name ~start_time (Machine_checkpoint.removal_error_to_string e)
        | Error (Machine_checkpoint.Not_removed _ as e) ->
          refuse ~class_:Tool_result.Runtime_failure ~tool_name ~start_time
            (Machine_checkpoint.removal_error_to_string e)))
;;

(* masc_msx_meta — which core this server linked, as [Msx_lane.core] reports
   it. Read-only: reads one module constant, moves nothing. *)
let handle_meta ?inventory_base_path ~tool_name ~start_time () =
  let inventory = match inventory_base_path with
    | None -> Ok []
    | Some base_path ->
        Result.map (fun carts ->
          let loaded, cartridge, disk = match Msx_lane.frame () with
            | None -> false, `Null, `Null
            | Some frame -> true,
                (match frame.Msx_lane.cartridge with None -> `Null | Some name -> `String name),
                (match frame.disk with None -> `Null | Some name -> `String name) in
          ["inventory", `Assoc [
            "carts", `List (List.map (fun name -> `String name) carts);
            "loaded", `Bool loaded; "cartridge", cartridge; "disk", disk]])
          (carts_available ~base_path) in
  match inventory with
  | Error message ->
      refuse ~class_:Tool_result.Runtime_failure ~tool_name ~start_time
        ("cartridge inventory cannot be listed: " ^ message)
  | Ok inventory ->
      Tool_result.make_ok ~tool_name ~start_time
        ~data:(`Assoc (["core", Msx_lane.core_to_yojson Msx_lane.core] @ inventory))
        ()
;;

(* masc_msx_checkpoint_info — what a saved slot holds, without restoring it.
   A restore replaces the machine every watcher shows, so asking about a slot
   must not be a restore in disguise. *)
let handle_checkpoint_info ~tool_name ~start_time ~base_path args =
  match checkpoint_slot args with
  | Error message -> reject ~tool_name ~start_time message
  | Ok slot ->
    let path = slot_path ~base_path slot in
    match Msx_lane.checkpoint_info ~path with
    | Ok info ->
      Tool_result.make_ok ~tool_name ~start_time
        ~data:
          (`Assoc
            ([ ("slot", `String slot)
             ; ("exists", `Bool info.exists)
             ; ("version", `Int info.version)
             ; ( "mtime_unix"
               , match info.mtime_unix with Some t -> `Float t | None -> `Null )
             ; ( "mtime_utc"
               , match info.mtime_utc with Some t -> `String t | None -> `Null )
             ; ("core_sha", match info.core_sha with Some s -> `String s | None -> `Null)
             ; ( "core_matches_current"
               , match info.core_sha with
                 | Some sha -> `Bool (String.equal sha Msx_lane.core.source_digest)
                 | None -> `Null )
             ; ( "cartridge"
               , match info.cartridge with Some c -> `String c | None -> `Null )
             ; ("disk", match info.disk with Some d -> `String d | None -> `Null)
             ; ("ledger_entries", `Int info.ledger_entries)
             ; ("byte_length", `Int info.byte_length)
             ; ("sha256", `String info.sha256)
             ]))
        ()
    | Error ((Msx_lane.Invalid_request _ | Msx_lane.No_machine | Msx_lane.Activity_disabled | Msx_lane.Activity_unobserved
             | Msx_lane.Dependency_unavailable _ | Msx_lane.No_room _) as e) ->
      reject ~tool_name ~start_time (Msx_lane.error_to_string e)
    | Error (Msx_lane.Effect_unknown message) ->
      Tool_result.make_err ~tool_name ~class_:Tool_result.Runtime_failure ~start_time message
    | Error (Msx_lane.Unreadable _ as e) ->
      refuse ~class_:Tool_result.Runtime_failure ~tool_name ~start_time
        (Msx_lane.error_to_string e)
;;

let handle_change_disk ~tool_name ~start_time ~base_path args =
  let request = match args with
    | `Assoc ["disk", `String disk] when disk <> "" -> Ok disk
    | _ -> Error "disk must name one .dsk image" in
  match request with
  | Error message -> reject ~tool_name ~start_time message
  | Ok disk -> (
    match resolve_cart ~base_path disk with
    | Error message -> reject ~tool_name ~start_time message
    | Ok path when not (is_dsk_path path) -> reject ~tool_name ~start_time "disk must be a .dsk image"
    | Ok path ->
      let backup_slot = Machine_checkpoint.slot_to_string Msx_lane.disk_change_backup_slot in
      let backup_path = slot_path ~base_path backup_slot in
      of_lane ~tool_name ~start_time ~extra:["backup_slot", `String backup_slot]
        (Msx_lane.change_disk ~path ~backup_path))
;;

let handle_export_disk ~tool_name ~start_time ~base_path args =
  match args with
  | `Assoc ["filename", `String filename] ->
    let catalog =
      try Ok (carts_dir ~base_path:(Unix.realpath base_path))
      with Unix.Unix_error (error, fn, arg) ->
        Error (Msx_lane.Unreadable
          (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))) in
    let result = Result.bind catalog (fun catalog_dir ->
      Msx_lane.export_disk ~catalog_dir ~filename) in
    (match result with
     | Ok (receipt : Msx_lane.disk_export) ->
       Tool_result.make_ok ~tool_name ~start_time ~data:(`Assoc [
         "filename", `String receipt.filename;
         "byte_length", `Int receipt.byte_length;
         "sha256", `String receipt.sha256;
         "source_disk", (match receipt.source_disk with None -> `Null | Some name -> `String name);
         "frame", `Int receipt.frame]) ()
     | Error error -> of_lane ~tool_name ~start_time (Error error))
  | _ -> reject ~tool_name ~start_time "filename must name one new catalog .dsk image"
;;

(* The worker parses a call's tool name once with [Msx_tool.of_name]. *)
let dispatch ~relay ~base_path ~slot_cap ~agent ~(tool : Msx_tool.t) ~arguments =
  let module T = Msx_tool in
  let tool_name = T.name tool and start_time = Tool_timing.start () in
  match tool with
  | T.Load -> handle_load ~relay ~tool_name ~start_time ~base_path ~agent_name:agent arguments
  | T.Eject -> handle_eject ~relay ~tool_name ~start_time ~agent_name:agent arguments
  | T.Save ->
    handle_checkpoint ~relay ~agent_name:agent ~restore:false ~tool_name ~start_time ~base_path
      ~slot_cap arguments
  | T.Delete -> handle_delete ~tool_name ~start_time ~base_path arguments
  | T.Restore ->
    handle_checkpoint ~relay ~agent_name:agent ~restore:true ~tool_name ~start_time ~base_path
      ~slot_cap arguments
  | T.Export_disk -> handle_export_disk ~tool_name ~start_time ~base_path arguments
  | T.Change_disk -> handle_change_disk ~tool_name ~start_time ~base_path arguments
  | T.Meta -> handle_meta ~tool_name ~start_time
      ?inventory_base_path:(if Tool_defaults.read get_bool arguments Tool_defaults.Masc_msx_meta.include_inventory then Some base_path else None) ()
  | T.Checkpoint_info -> handle_checkpoint_info ~tool_name ~start_time ~base_path arguments
  | T.Press -> handle_press ~tool_name ~start_time ~who:agent arguments
  | T.Step -> handle_step ~tool_name ~start_time arguments
  | T.Step_until_change -> handle_step_until_change ~tool_name ~start_time arguments
  | T.Peek -> handle_peek ~tool_name ~start_time arguments
  | T.Ram_diff -> handle_ram_diff ~tool_name ~start_time ()
  | T.Screen -> handle_screen ~tool_name ~start_time arguments
