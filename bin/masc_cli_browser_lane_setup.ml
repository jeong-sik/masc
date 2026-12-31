module Addon_setup = Masc.Browser_addon_setup
module Ego_setup = Masc.Browser_lane_ego_setup

(* [Source] writes the table one browser source starts from. *)
type mode = Addon | Source of Browser_lane.Backend.t

let all_modes = Addon :: List.map (fun source -> Source source) Browser_lane.Backend.all

let mode_name = function
  | Addon -> "addon"
  | Source source -> Browser_lane.Backend.to_wire source

let refuse_with status message =
  prerr_endline message;
  status

let refuse message = refuse_with 1 message

(* A workspace whose config root is not there yet: nothing in the request was
   wrong, and the first server start writes the root, so a run after it
   declares the Add-on. scripts/install-local-build.sh tells this status apart
   from a refusal. *)
let no_config_root_status = 3

open Result.Syntax

(* An option only some modes use. Naming one where no chosen mode uses it is
   refused: it would otherwise be accepted and do nothing. *)
let misplaced ~modes options =
  List.find_map
    (fun (flag, given, applies_to) ->
       if given && not (List.exists (fun mode -> List.mem mode modes) applies_to)
       then
         Some
           (Printf.sprintf "%s only applies with %s." flag
              (String.concat " or " (List.map (fun mode -> "--mode " ^ mode_name mode) applies_to)))
       else None)
    options

let source_plan ~store = function
  | None -> Ok None
  | Some (source, command) ->
    Ego_setup.plan
      ~find:(fun () -> Ego_setup.installed source)
      { Ego_setup.store; source; command }
    |> Result.map Option.some
    |> Result.map_error (Ego_setup.error_message ~source)

let table_path source = Browser_configuration.source_path (Masc.Browser_ego_installation.table source)

let describe_space = function
  | Browser_configuration.Profiled_space { name; profile_id } ->
    Printf.sprintf "%s, in Profile %s" name profile_id
  | Agent_space id -> Printf.sprintf "#%d (existing agent Space)" id
  | Claim_operator_space id -> Printf.sprintf "#%d (the operator's, claimed when the Keeper asks)" id

let print_space source = function
  | None -> Printf.printf "  space    none declared; add a [%s.space] table to runtime.toml\n" (table_path source)
  | Some space -> Printf.printf "  space    %s\n" (describe_space space)

(* Without a mode nothing is written: this says which task space runtime.toml
   declares for each browser source. *)
let show ~base_path ~(store : Masc.Runtime_table_edit.store) =
  Printf.printf "Browser lane for %s\n" base_path;
  (match store.observe () with
   | Error (Masc.Runtime_table_edit.Missing _) ->
     Printf.printf "%s is not there yet; run masc init first.\n" store.path
   | Error (Masc.Runtime_table_edit.Unreadable { reason; _ }) ->
     Printf.printf "%s cannot be read: %s\n" store.path reason
   | Ok observation ->
     (match Browser_configuration.of_text observation.Runtime_config_projection.source_text with
      | Error detail -> Printf.printf "%s does not parse: %s\n" store.path detail
      | Ok configuration ->
        List.iter (fun source ->
          let path = table_path source in
          match Browser_configuration.source_table (Masc.Browser_ego_installation.table source) configuration with
          | None ->
            Printf.printf "%s has no [%s] table; --mode %s writes it.\n" store.path path
              (mode_name (Source source))
          | Some { Browser_configuration.command; space } ->
            Printf.printf "[%s] in %s:\n" path store.path;
            Printf.printf "  command  %s\n" command;
            print_space source space) Browser_lane.Backend.all));
  0

let ego_key_names keys = String.concat ", " (List.map Ego_setup.key_name keys)

let print_next ~command : Browser_lane.Backend.t -> unit = function
  | Masc ->
    print_endline "Next, for masc's own browser:";
    let command = Filename.quote command in
    Printf.printf
      "  1. Sign in to the sites the Keepers work on: %s login URL\n\
      \     It opens this browser's own profile in an ordinary window, and the sign-ins stay \
       there. Close that window when you are done.\n"
      command;
    Printf.printf
      "  2. Restart the MASC server to load runtime.toml. The Add-on then starts the browser and \
       opens the Space. To sign in to another site later, close the browser first: %s quit\n"
      command;
    print_endline
      "While ego lite serves a connection too, an automatic choice takes this browser; ego lite \
       is taken when it has none.";
    print_endline
      "Keepers act with the cookies of that profile: they can read and post as whoever is \
       signed in there."
  | Ego ->
  print_endline "Next, for the ego lite task spaces:";
  print_endline
    "  Restart the MASC server to load runtime.toml. A browser Add-on that was attached \
     before keeps its old settings until it is detached; the server attaches its declaration \
     again on the next maintenance pass. The Add-on then opens the task space and lists it as \
     ego lite among the live connections. Detaching stops the SDK session without finishing \
     the Space or discarding browser-backed files. Complete a successful task explicitly \
     with the finish_space browser action.";
  print_endline
    "  Declare the Space the Add-on serves as [browser.live.ego.space] in runtime.toml, with \
     the Profile it lives in (ego lite's profiles() id, not its name): name and profile for \
     a Space the Add-on creates or resumes there, agent_space_id for an existing agent Space, \
     operator_space_id for a Space you made, which the Keeper claims when asked. The Add-on \
     does not start until one is declared.";
  print_endline
    "Keepers act only on the pages the space opens, with the cookies of your ego lite \
     profile: they can read and post as you on the sites you are logged in to there."

let print_source ~runtime_config_path ~source plan =
  let { Browser_configuration.command; space } = Ego_setup.table plan in
  let path = table_path source in
  print_endline "";
  (match Ego_setup.change plan with
   | Ego_setup.Created -> Printf.printf "Wrote [%s] to %s:\n" path runtime_config_path
   | Ego_setup.Updated keys ->
     Printf.printf "Changed %s in [%s] of %s:\n" (ego_key_names keys) path runtime_config_path
   | Ego_setup.Unchanged ->
     Printf.printf
       "[%s] in %s was already there and is left as it is. To change the command, name it \
        with --%s-command:\n"
       path runtime_config_path (mode_name (Source source)));
  Printf.printf "  command  %s\n" command;
  print_space source space;
  Option.iter (fun (version, engine) ->
      Printf.printf "  answered %s %s, Chromium %s\n"
        (match source with
         | Browser_lane.Backend.Ego -> "ego lite"
         | Masc -> Masc.Browser_runtime_dependencies.(name Masc_browser))
        version engine)
    (Ego_setup.versions plan);
  print_endline "";
  print_next ~command source

(* Every route runs in a browser Add-on, one per source, so every mode
   declares the sources the workspace runs. *)
let print_addon (installed : Addon_setup.installed) =
  let source = Browser_lane.Backend.to_wire installed.backend in
  Printf.printf "Browser Add-on package (%s)  %s (%s)\n" source installed.package_directory
    (match installed.files_written, installed.files_removed with
     | 0, [] -> "already this build's"
     | written, [] -> Printf.sprintf "%d files written" written
     | written, removed ->
       Printf.sprintf "%d files written, %d removed" written (List.length removed));
  List.iter (Printf.printf "  removed %s\n") installed.files_removed;
  (match installed.declaration with
   | Addon_setup.Created { path } ->
     Printf.printf "Declared the %s browser Add-on in %s\n" source path
   | Addon_setup.Present { path; manifest_path = named; this_build; enabled; needs_operator_authority } ->
     Printf.printf "The %s browser Add-on is declared in %s\n" source path;
     if not this_build
     then
       Printf.printf
         "It names the package %s, not the one this masc carries, and is left as it is. To \
          use this build's package, write %s there.\n"
         named
         (Toml_line_editor.scalar_line ~key:"manifest_path" ~value:installed.manifest_path);
     if needs_operator_authority then
       Printf.printf "The host process cannot attach until the operator adds operator_authority = true to %s. This file was left unchanged.\n" path;
     if not enabled then print_endline "Its enabled = false keeps it detached.");
  match installed.missing_programs with
  | [] -> ()
  | missing ->
    Printf.printf
      "Not found beside masc or on PATH: %s. The release installer (scripts/install.sh) and \
       scripts/install-local-build.sh install them beside masc; the server looks for them \
       the same way.\n"
      (String.concat ", " missing)

let print_addons (installed : Addon_setup.installed list) =
  match installed with
  | [] ->
    print_endline
      "No browser source runs here: runtime.toml has no browser table. No browser Add-on was \
       declared."
  | _ :: _ ->
    List.iter print_addon installed;
    if List.exists (fun (one : Addon_setup.installed) ->
        match one.declaration with Addon_setup.Created _ -> true | Addon_setup.Present _ -> false) installed
    then print_endline
        "The MASC server attaches a declared Add-on when it starts and on its maintenance pass; \
         set enabled = false in its declaration to keep it detached."

(* Whether this command runs the browser Add-on step, and what its refusal
   means. --mode addon requires it: a refusal is the command's. Every other
   mode offers it: a refusal is reported and that mode's own steps go on, so
   a Lane directory problem never stops a host refresh or a table write.
   --no-addon skips it. *)
type addon_choice = Require_addon | Offer_addon | Skip_addon

type 'a addon_step = Not_run | Reported of string | Done of 'a

let step_refusal choice message =
  match choice with
  | Require_addon -> Error message
  | Offer_addon | Skip_addon -> Ok (Reported message)

let addon_refusal choice error = step_refusal choice (Addon_setup.error_message error)

let addon_plan_status : Addon_setup.error -> int = function
  | Addon_setup.Config_root_missing _ -> no_config_root_status
  | Addon_setup.Base_path_not_absolute _
  | Addon_setup.Embedded_package_invalid _
  | Addon_setup.Package_unwritable _
  | Addon_setup.Package_unloadable _
  | Addon_setup.Inventory_unreadable _
  | Addon_setup.Declared_more_than_once _
  | Addon_setup.Declaration_unloadable _
  | Addon_setup.Declaration_refused _ -> 1

(* The browser sources this workspace runs, one package each: a source
   whose table runtime.toml has or this run writes. Whether a source runs is
   its declaration's enabled. The second list holds the sources that run
   only once this run writes their table. *)
let addon_sources ~(configuration : Browser_configuration.t) ~modes =
  let table_present source =
    Option.is_some (Browser_configuration.source_table (Masc.Browser_ego_installation.table source) configuration) in
  let written_here source = List.mem (Source source) modes in
  let sources = List.filter (fun backend -> table_present backend || written_here backend)
      Browser_lane.Backend.all in
  sources, List.filter (fun backend -> written_here backend && not (table_present backend)) sources

(* No runtime.toml configures no source. Which sources one that does not
   parse runs is not known. *)
let runtime_browser_configuration (store : Masc.Runtime_table_edit.store) =
  let unknown detail =
    Printf.sprintf "%s does not parse, so which browser sources it runs is not known: %s"
      store.path detail
  in
  match store.observe () with
  | Error (Masc.Runtime_table_edit.Missing _) -> Ok Browser_configuration.none
  | Error (Masc.Runtime_table_edit.Unreadable { reason; _ }) -> Error (unknown reason)
  | Ok observation ->
    Browser_configuration.of_text observation.Runtime_config_projection.source_text |> Result.map_error unknown

let plan_addon ~base_path ~store ~modes choice =
  match choice with
  | Skip_addon -> Ok Not_run
  | Require_addon | Offer_addon ->
    (match runtime_browser_configuration store with
     | Error message -> step_refusal choice message |> Result.map_error (fun message -> 1, message)
     | Ok configuration ->
       let sources, awaiting = addon_sources ~configuration ~modes in
       (match Addon_setup.plan ~base_path ~sources with
        | Ok plan -> Ok (Done (plan, awaiting))
        | Error error ->
          addon_refusal choice error
          |> Result.map_error (fun message -> addon_plan_status error, message)))

let print_addon_skipped message =
  prerr_endline ("The browser Add-on step stopped: " ^ message)

let install
      ~base_path
      ~(store : Masc.Runtime_table_edit.store)
      ~modes
      ~addon_choice
      ~table
  =
  (* Every refusal of the modes' own steps comes before the first write. The
     browser Add-on step refuses what it can there too, and the rest after it
     wrote a package ({!Addon_setup.apply}); see [addon_refusal]. *)
  let planned =
    let refused result = Result.map_error (fun message -> 1, message) result in
    let* addon = plan_addon ~base_path ~store ~modes addon_choice in
    let* source = refused (source_plan ~store table) in
    Ok (addon, source)
  in
  match planned with
  | Error (status, message) -> refuse_with status message
  | Ok (addon, source_table) ->
    (* Write the table, then the browser source's package and declaration.
       A source whose table this run writes is declared only once that table
       is written, since its worker fails without it. A refusal retains what
       was completed before it. Setup does not attach the browser Add-on or
       start its browser. *)
    let written, refusal =
      match table, source_table with
      | None, (None | Some _) | Some _, None -> None, None
      | Some (source, _), Some plan ->
        (match Ego_setup.apply plan with
         | Ok () -> Some (source, plan), None
         | Error error -> None, Some (Ego_setup.error_message ~source error))
    in
    Option.iter (fun (source, plan) ->
      print_source ~runtime_config_path:store.path ~source plan) written;
    let table_written source = Option.equal ( = ) (Option.map fst written) (Some source) in
    let addon =
      match addon with
      | Not_run -> Ok ()
      | Reported message -> Ok (print_addon_skipped message)
      | Done (plan, awaiting) ->
        let unwritten = List.filter (fun backend -> not (table_written backend)) awaiting in
        let { Addon_setup.installed = applied; refusal = stopped } =
          Addon_setup.apply (Addon_setup.without unwritten plan)
        in
        print_endline "";
        (match applied, stopped, unwritten with
         | [], Some _, ([] | _ :: _) | [], None, _ :: _ -> ()
         | [], None, [] | _ :: _, (None | Some _), ([] | _ :: _) -> print_addons applied);
        (match unwritten with
         | [] -> ()
         | _ :: _ ->
           Printf.printf "Not declared, since its table was not written: %s\n"
             (String.concat ", " (List.map Browser_lane.Backend.to_wire unwritten)));
        (match stopped with
         | None -> Ok ()
         | Some error ->
           addon_refusal addon_choice error
           |> Result.map (function
             | Reported message -> print_addon_skipped message
             | Not_run | Done _ -> ()))
    in
    (match refusal, addon with
     | Some message, Ok () -> refuse message
     | Some message, Error addon_message ->
       prerr_endline addon_message;
       refuse message
     | None, Error message -> refuse message
     | None, Ok () -> 0)

let run
      ~base_path
      ~runtime_config_path
      ~server_port
      ~modes:requested
      ~no_addon
      ~commands
  =
  let modes = List.filter (fun mode -> List.mem mode requested) all_modes in
  let sources = List.filter_map (function Source source -> Some source | Addon -> None) modes in
  match
    misplaced
      ~modes
      (List.map (fun (source, command) ->
          "--" ^ mode_name (Source source) ^ "-command", Option.is_some command, [ Source source ]) commands
       @ [ "--no-addon", no_addon, List.map (fun source -> Source source) Browser_lane.Backend.all ])
  with
  | Some message -> refuse message
  | None ->
    (match modes with
     | [] -> show ~base_path ~store:(Masc.Runtime_table_edit.file_store ~runtime_config_path)
     | _ :: _ when List.mem Addon modes && no_addon ->
       refuse "--no-addon contradicts --mode addon."
     | _ :: _ when List.compare_length_with sources 1 > 0 ->
       refuse
         (Printf.sprintf "%s each write a table of runtime.toml. Run this once for each."
            (String.concat " and " (List.map (fun source -> "--mode " ^ mode_name (Source source)) sources)))
     | _ :: _ ->
       let table = List.nth_opt sources 0
         |> Option.map (fun source -> source, Option.join (List.assoc_opt source commands)) in
       let install_with store =
         install
           ~base_path
           ~store
           ~modes
           ~addon_choice:
             (if List.mem Addon modes then Require_addon
              else if no_addon then Skip_addon
              else Offer_addon)
           ~table
       in
       let file = Masc.Runtime_table_edit.file_store ~runtime_config_path in
       if Option.is_none table
       then install_with file
       else
         (* RFC-0482 §3.2: while the process that holds the workspace lease
            announces the port as its server, it is the writer. The tables are
            planned against the text it holds and committed through its text
            route; with nothing holding the lease, the command reads and
            writes the file itself. *)
         (match server_port with
          | Error message -> refuse message
          | Ok server_port ->
            let routed =
              Masc_cli_runtime_config_remote.with_client (fun ~clock ->
                match
                  Masc_cli_runtime_config_remote.find_to_save ~clock ~base_path
                    ~port:server_port
                with
                | Error message -> `Refused message
                | Ok Masc_cli_runtime_config_remote.No_server -> `Local
                | Ok (Masc_cli_runtime_config_remote.Running_server server) ->
                  (match Masc_cli_runtime_config_remote.table_store ~clock server with
                   | Error message -> `Refused message
                   | Ok store -> `Installed (install_with store)))
            in
            (match routed with
             | `Refused message -> refuse message
             | `Local -> install_with file
             | `Installed code -> code)))

open Cmdliner

let cmd =
  let modes =
    Arg.(
      value
      & opt_all
          (enum
             (List.map
                (fun mode -> mode_name mode, mode)
                all_modes))
          []
      & info
          [ "mode" ]
          ~docv:"MODE"
          ~doc:
            "How to connect a browser: addon writes the browser Add-on package of each \
             browser source the workspace runs to .masc/packages/browser-<source> and \
             declares it when no declaration of that source exists, which every other \
             mode also does; ego writes the [browser.live.ego] table so the browser \
             Add-on serves ego lite task spaces; masc writes the [browser.live.masc] table \
             so it serves the Chromium masc runs itself. addon can be given beside one of \
             the others. Without a mode nothing is written and the current state is printed.")
  in
  let ego_command =
    Arg.(
      value
      & opt (some string) None
      & info
          [ "ego-command" ]
          ~docv:"FILE"
          ~doc:
            "With --mode ego, the ego-browser executable, an absolute path. By default \
             the first ego-browser that answers --version, on PATH or in ~/.local/bin. It \
             must answer with ego lite's and Chromium's versions. A table that is already \
             there keeps its value unless this is given.")
  in
  let masc_command =
    Arg.(
      value
      & opt (some string) None
      & info
          [ "masc-command" ]
          ~docv:"FILE"
          ~doc:
            "With --mode masc, the masc-browser executable, an absolute path. By default \
             the first masc-browser that answers --version, on PATH or in ~/.local/bin. A \
             table that is already there keeps its value unless this is given.")
  in
  let no_addon =
    Arg.(
      value
      & flag
      & info
          [ "no-addon" ]
          ~doc:
            "Leave the browser Add-on package and its declaration as they are. Every \
             mode but addon otherwise writes the package and declares it when the \
             workspace has none.")
  in
  Cmd.v
    (Cmd.info
       "browser-lane-setup"
       ~doc:"Connect this workspace's browser lane to a browser."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "It starts no browser: the browser Add-on the server attaches starts it."
         ; `P
             "Every route runs in a browser Lane Add-on, one per browser source, so every \
              mode also writes the package of each source the workspace runs to \
              .masc/packages/browser-<source> and, when the workspace has no declaration of \
              that source, creates browser-<source>.toml in its Lane directory. A source \
              runs when runtime.toml has its table or the mode writes it. A source \
              whose table the mode writes is declared once that table is written. A declaration's enabled switches its source on or off. An existing \
              declaration is left as it is. \
              The server attaches the Add-ons when it starts and on its maintenance pass. \
              Outside --mode addon a refusal of that step is reported and the mode goes on; \
              --no-addon skips it."
         ; `P
             "--mode ego writes [browser.live.ego]: the ego-browser the browser Add-on runs, \
              after checking that it answers --version. It writes no Space. Declare the Space \
              the Add-on serves as the [browser.live.ego.space] table in runtime.toml, with \
              the Profile it lives in. An existing table keeps its values unless they are \
              named. The server reads the table when it starts."
         ; `P
             "--mode masc writes [browser.live.masc]: the masc-browser the browser Add-on \
              runs, and the Space masc in that browser's one Profile, so the Add-on starts \
              without another edit. masc-browser login URL signs that Profile in. An \
              automatic choice takes this browser while it serves a connection, and ego lite \
              otherwise."
         ; `P
             "While a server holds this workspace and announces its port, the table \
              is planned against the runtime.toml the server holds and saved through it; \
              with nothing holding the workspace it is written to the file. The server's \
              port is MASC_HTTP_PORT, the workspace's saved port or the default. While \
              the server is still starting, while the workspace is held by a process that \
              does not announce that port, or while no local-operator session is available \
              (masc login), nothing is set up."
         ])
    Term.(
      const (fun base_path requested_base_path modes no_addon
                  ego_command masc_command ->
        run
          ~base_path
          (* The file the server and masc doctor read. *)
          ~runtime_config_path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
          (* The server's port is resolved without a flag: MASC_HTTP_PORT, the
             workspace's saved port, the default. *)
          ~server_port:
            (Masc_cli_workspace.resolve_connection_port requested_base_path None
             |> Result.map Workspace_connection.to_int
             |> Result.map_error Workspace_connection.error_message)
          ~modes ~no_addon
          ~commands:[ Browser_lane.Backend.Ego, ego_command; Browser_lane.Backend.Masc, masc_command ])
      $ Masc_cli_workspace.base_path
      $ Masc_cli_workspace.requested_base_path
      $ modes
      $ no_addon
      $ ego_command
      $ masc_command)
