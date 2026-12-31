(* See the interface. *)

open Cmdliner

module Keeper_config = Masc.Keeper_config
module Keeper_microvm_backend = Masc.Keeper_microvm_backend

let name_flag =
  let doc = "Keeper handle to create. Required unless --edit is given." in
  Arg.(value & opt string "" & info [ "name" ] ~docv:"NAME" ~doc)

let instructions_flag =
  let doc =
    "What this Keeper is for. Required for a new Keeper. Leave empty on an \
     update to keep its existing instructions."
  in
  Arg.(value & opt string "" & info [ "instructions" ] ~docv:"TEXT" ~doc)

let sandbox_profile_flag =
  let doc =
    "Sandbox isolation profile (docker, microvm or remote_ssh). Omit all \
     sandbox flags to create a new Keeper on the configured Firecracker \
     workspace pool. That path refuses to update existing Keepers."
  in
  Arg.(value & opt string "" & info [ "sandbox-profile" ] ~docv:"PROFILE" ~doc)

let sandbox_image_flag =
  let doc =
    Printf.sprintf
      "Name of the image the Keeper's container runs in, from the host's image \
       catalog (sandbox-images.toml). Required with --sandbox-profile docker \
       or microvm: the server refuses a Keeper that names none rather than \
       choosing one for it. %s carries no language toolchain; a Keeper that \
       builds code names an image that does."
      Keeper_sandbox_image_version.(base_embedded.name)
  in
  Arg.(value & opt (some string) None & info [ "sandbox-image" ] ~docv:"NAME" ~doc)

let network_mode_flag =
  (* Spellings and behaviour both come from the typed owner through
     [Masc_cli_keeper_create.network_mode_behaviours], so a mode the owner
     gains is in this help text without an edit here. *)
  let doc =
    Printf.sprintf
      "Whether the sandbox guest reaches the network (%s). Required with \
       an explicit sandbox profile. A managed workspace pool follows its own internet setting. %s"
      (String.concat ", " (List.map fst Masc_cli_keeper_create.network_mode_behaviours))
      (String.concat
         " "
         (List.map
            (fun (spelling, behaviour) -> Printf.sprintf "With %s, %s" spelling behaviour)
            Masc_cli_keeper_create.network_mode_behaviours))
  in
  Arg.(value & opt (some string) None & info [ "network-mode" ] ~docv:"MODE" ~doc)

let microvm_backend_flag =
  let doc =
    Printf.sprintf
      "MicroVM runtime (%s), valid only with --sandbox-profile microvm. \
       Linux requires an explicit backend. Firecracker needs KVM and a promoted kernel and root filesystem."
      (String.concat ", " Keeper_microvm_backend.valid_strings)
  in
  Arg.(value & opt (some string) None & info [ "microvm-backend" ] ~docv:"BACKEND" ~doc)

let remote_endpoint_flag =
  let doc =
    "Endpoint registry name under [exec.ssh.endpoints.<name>] in runtime.toml. \
     The server requires one with --sandbox-profile remote_ssh."
  in
  Arg.(
    value & opt (some string) None & info [ "remote-endpoint" ] ~docv:"NAME" ~doc)

let mention_target_flag =
  let doc =
    "Direct-mention token that wakes this Keeper. Repeatable. Omitted \
     entirely, the server uses the Keeper's own name."
  in
  Arg.(
    value & opt_all string [] & info [ "mention-target" ] ~docv:"TOKEN" ~doc)

let board_interest_flag =
  let doc =
    "Semantic topic for targetless Board discovery. Repeatable. Omit every \
     value, or pass none in the editor form, to keep targetless discovery off."
  in
  Arg.(
    value & opt_all string [] & info [ "board-interest" ] ~docv:"TOPIC" ~doc)

let skill_flag =
  let doc =
    "Exact Keeper Skill name to select. Repeatable. Omitted entirely, the \
     selection is left to the server."
  in
  Arg.(value & opt_all string [] & info [ "skill" ] ~docv:"NAME" ~doc)

let no_skills_flag =
  let doc =
    "Select no Skills at all. This is the empty selection, which repeating \
     --skill zero times cannot say: omitting --skill leaves the selection \
     alone, and this clears it."
  in
  Arg.(value & flag & info [ "no-skills" ] ~doc)

let max_context_override_flag =
  let doc = "Absolute context token limit for this Keeper. 0 clears it." in
  Arg.(
    value
    & opt (some int) None
    & info [ "max-context-override" ] ~docv:"N" ~doc)

let activation_mode_flag =
  Arg.(value & opt (some (enum ["manual", "manual"; "on_demand", "on_demand";
                               "autonomous", "autonomous"])) None
       & info ["activation-mode"] ~docv:"MODE"
           ~doc:"Activation: manual, on_demand, or autonomous.")

(* These options name the request target. The workspace named by [--base-path]
   supplies the local-operator credential and the saved port when the command
   resolves its target through the workspace configuration. *)
let host_flag =
  let doc =
    "Loopback host of the running masc server this declaration is sent to \
     (127.0.0.1, localhost, or ::1). Non-loopback hosts are refused before \
     any socket opens because local-operator Admin credentials are strictly \
     loopback-only. Without it, the host is found as the server finds the \
     address it binds: MASC_HOST, [transport] host of the workspace's \
     runtime.toml, then the runtime.toml this masc build carries. A server \
     bound to 0.0.0.0 is reached on 127.0.0.1."
  in
  Masc_cli_workspace.resolved_host Arg.(value & opt (some string) None & info [ "host" ] ~docv:"HOST" ~doc)

let port_flag =
  let doc =
    "Port of the running masc server this declaration is sent to. This is a \
     request target, not a port to listen on. Without it, the port is found \
     as every other command finds it: MASC_HTTP_PORT, the workspace's saved \
     port, then the default port."
  in
  Masc_cli_workspace.resolved_port Arg.(value & opt (some int) None & info [ "p"; "port" ] ~docv:"PORT" ~doc)

let create_only_flag =
  let doc =
    "Ask the server to refuse an existing name without changing its settings. \
     Works with declaration flags and --edit."
  in
  Arg.(value & flag & info [ "create-only" ] ~doc)

let edit_flag =
  let doc =
    "Open the declaration in EDITOR or VISUAL. Requires a terminal and \
     cannot be combined with declaration flags. For an existing Keeper, \
     empty instructions keep its role. The other values left in the form \
     are applied, including the activation mode, sandbox image and Board interests."
  in
  Arg.(value & flag & info [ "edit" ] ~doc)

let flags_term =
  let build
        name
        instructions
        sandbox_profile
        sandbox_image
        network_mode
        microvm_backend
        remote_endpoint
        mention_targets
        board_interests
        skill_names
        no_skills
        max_context_override
        activation_mode
    : (Masc_cli_keeper_create.flags, string) result
    =
    let selected_skills =
      match skill_names, no_skills with
      | _ :: _, true ->
        Error
          "masc keeper-create: --skill and --no-skills contradict each other. \
           Nothing was created."
      | [], true -> Ok (Some [])
      | [], false -> Ok None
      | (_ :: _ as names), false -> Ok (Some names)
    in
    match selected_skills with
    | Error message -> Error message
    | Ok skills ->
      Masc_cli_keeper_create.flags_of_strings
        ~name ~instructions ~sandbox_profile ~sandbox_image ~network_mode
        ~microvm_backend ~remote_endpoint ~mention_targets ~board_interests
        ~skills ~max_context_override ~activation_mode
  in
  Term.(
    const build
    $ name_flag
    $ instructions_flag
    $ sandbox_profile_flag
    $ sandbox_image_flag
    $ network_mode_flag
    $ microvm_backend_flag
    $ remote_endpoint_flag
    $ mention_target_flag
    $ board_interest_flag
    $ skill_flag
    $ no_skills_flag
    $ max_context_override_flag
    $ activation_mode_flag)

(* [--edit] takes the whole declaration from the editor, so a flag passed
   alongside it would be read by nobody. Naming the conflict costs one
   comparison; dropping the flags silently is the shape this command exists to
   stop. *)
let flags_are_absent
      ({ name; instructions; sandbox_profile; sandbox_image; network_mode; microvm_backend
       ; remote_endpoint; mention_targets; board_interests; skills; max_context_override
       ; activation_mode } : Masc_cli_keeper_create.flags)
  =
  String.equal (String.trim name) ""
  && String.equal (String.trim instructions) ""
  && Option.is_none sandbox_profile
  && Option.is_none sandbox_image
  && Option.is_none network_mode
  && Option.is_none microvm_backend
  && Option.is_none remote_endpoint
  && List.is_empty mention_targets
  && List.is_empty board_interests
  && Option.is_none skills
  && Option.is_none max_context_override
  && Option.is_none activation_mode

let edit_conflict_message =
  "masc keeper-create: --edit takes the declaration from the editor, so it \
   cannot be combined with the declaration flags. Nothing was created."

let declaration_from_editor () =
  match
    Masc_cli_keeper_create.form_input_refusal
      ~stdin_is_tty:(Unix.isatty Unix.stdin)
      ~editor:(Masc_cli_editor.editor_command ())
  with
  | Some message -> Error message
  | None ->
    (* This process is not a TUI: it never left cooked mode, so there is no
       terminal state to hand back and none to reclaim. *)
    (match
       Masc_cli_editor.roundtrip
         ~restore:(fun () -> ())
         ~reenter:(fun () -> ())
         Masc_cli_keeper_create.form_stem
     with
     | Error abort ->
       Error
         (Printf.sprintf
            "masc keeper-create --edit: %s. Nothing was created."
            (Masc_cli_editor.abort_detail ~ko:false abort))
     | Ok edited -> Masc_cli_keeper_create.declaration_of_form edited)

(* The keeper name becomes a path segment in the request URL, so it is both
   checked and encoded. [Keeper_config.validate_name] runs first and admits
   only [A-Za-z0-9._-], which makes the encoding a no-op today -- and that is
   the reason to have it rather than to skip it: relying on the two staying in
   step leaves a widened name grammar to show up as a malformed request line.
   The TUI's own keeper calls encode the same segment.

   Authentication uses the workspace's loopback local-operator Admin session
   under [<base_path>/.masc/auth/local-operator.{session,key}] and fails closed
   when [--host] is non-loopback or no local-operator credential is available. *)
let post_declaration ~base_path ~host ~port (request : Masc_cli_keeper_create.request) =
  let keeper_name = request.keeper_name in
  match Masc_cli_keeper_create.target_origin ~host ~port with
  | Error message ->
    prerr_endline message;
    2
  | Ok origin ->
    let url =
      Printf.sprintf "%s/api/v1/keepers/%s/up" origin (Uri.pct_encode keeper_name)
    in
    (* The wait below has no fixed end, so say what it is waiting for. *)
    prerr_endline
      (Printf.sprintf
         "Waiting for the server to start %s. A remote_ssh Keeper waits \
          while the server checks its endpoint."
         keeper_name);
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Eio_context.set_env env;
          Eio_context.set_switch sw;
          Eio_context.set_net (Eio.Stdenv.net env);
          Eio_context.set_clock (Eio.Stdenv.clock env);
          (* The server answers an up only when the work ends: once
             the keepalive lane is running, after the sandbox preflight. A
             remote_ssh preflight alone runs one ssh command per check, each
             under the endpoint's own timeout, and took 13s against a live
             endpoint. A fixed request window shorter than that work reports
             a keeper that was created as a failure, so this request waits
             for the answer, as the TUI's [Until_answer] posts do. A server
             that cannot be reached still fails at connect, as before. *)
          Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
            let clock = Eio.Stdenv.clock env in
            let post_with headers =
              Masc_http_client.post_sync ~clock ~url ~headers ~body:request.body ()
            in
            match
              Masc_cli_owner_upgrade.ensure_local_operator_session ~clock ~origin ~base_path
            with
            | Error reason -> Masc_cli_keeper_create.Unauthorized reason
            | Ok cookie ->
              let response =
                match post_with (Masc_cli_owner_upgrade.session_headers ~origin cookie) with
                | Ok (401, first_body) when Authz_local_operator.has_key ~base_path ->
                  (match
                     Masc_cli_owner_upgrade.refresh_local_operator_session ~clock ~origin ~base_path
                   with
                   | Ok refreshed ->
                     post_with (Masc_cli_owner_upgrade.session_headers ~origin refreshed)
                   | Error _ -> Ok (401, first_body))
                | Ok _ | Error _ as other -> other
              in
              (match response with
               | Error message -> Masc_cli_keeper_create.Unreachable message
               | Ok (status, response_body) ->
                 Masc_cli_keeper_create.outcome_of_response request ~status ~body:response_body))))
    in
    let text, code = Masc_cli_keeper_create.render request outcome in
    if code = 0 then print_endline text else prerr_endline text;
    code

let run base_path host port flags_result edit create_only =
  let implicit_pool =
    not edit && Result.fold ~ok:Masc_cli_keeper_create.workspace_default_requested
      ~error:(fun _ -> false) flags_result
  in
  let create_only = create_only || implicit_pool in
  let declaration_result =
    match edit, flags_result with
    | true, Ok flags when not (flags_are_absent flags) ->
      Error edit_conflict_message
    | true, Error _ -> Error edit_conflict_message
    | true, Ok _ -> declaration_from_editor ()
    | false, Error message -> Error message
    | false, Ok (flags : Masc_cli_keeper_create.flags) ->
      (match Masc_cli_keeper_create.declaration_of_flags flags with
       | Error message -> Error message
       | Ok declaration -> Ok (declaration, String.trim flags.name))
  in
  match Result.bind declaration_result (Masc_cli_keeper_create.request_of_declaration ~create_only) with
  | Error message ->
    prerr_endline message;
    2
  | Ok request ->
    let keeper_name = request.keeper_name in
    if not (Keeper_config.validate_name keeper_name)
    then (
      prerr_endline (Keeper_config.invalid_name_error keeper_name);
      prerr_endline "Nothing was created.";
      2)
    else (
      if implicit_pool then
        prerr_endline
          "Requesting the default Firecracker workspace. Files persist when the VM stops. \
           The guest has no internet access.";
      post_declaration ~base_path ~host ~port request)

let cmd =
  let doc = "Create a Keeper from the command line." in
  let example =
    String.concat
      "\n"
      [ "  masc keeper-create --create-only --name scout --sandbox-profile docker"
      ; "                     --sandbox-image base --network-mode inherit"
      ; "                     --instructions 'Search the web.'"
      ; ""
      ; "  masc keeper-create --create-only --name builder --sandbox-profile microvm"
      ; "                     --microvm-backend firecracker --sandbox-image base"
      ; "                     --network-mode none --instructions 'Inspect local files.'"
      ; ""
      ; "  masc keeper-create --edit"
      ]
  in
  let man =
    [ `S Manpage.s_description
    ; `P
        "Sends one create-or-update declaration to a local running server at \
         --host/--port. The Keeper starts immediately: the server boots it \
         inside the same call, and a create answers only once its keepalive \
         lane is running. This command waits for that answer: a remote_ssh \
         Keeper can take longer than a usual request while the server checks \
         its endpoint."
    ; `P
        "--host must be a loopback address (127.0.0.1, localhost, or ::1). \
         --base-path selects the workspace whose local-operator Admin credential \
         is under <base_path>/.masc/auth/local-operator.{session,key}. \
         Without --port, the target port comes from MASC_HTTP_PORT, then the \
         selected workspace's saved port, then the default port. Use --base-path \
         for a scratch workspace and pass --port to select its server explicitly."
    ; `P
        "Operator Keeper creation requires an active Admin browser session. \
         This command authenticates strictly through the loopback \
         local-operator session and fails closed without sending any request \
         when --host is non-loopback or the local-operator credential is \
         missing."
    ; `P
        "With all sandbox flags omitted, a new Keeper uses the installed \
         workspace pool and its Firecracker guest. This requires \
         a configured default and always implies --create-only. With an \
         explicit profile or --edit, --network-mode is required. The \
         server's default for docker and microvm is none, which \
         gives the guest no network at all, so a Keeper whose work is web \
         search or repository traffic has to say here which network it gets. \
         This command refuses rather than choosing for you. The modes, from \
         the server's own list:"
    ]
    (* One item per mode, rendered from the typed owner: a mode the owner
       gains is in this manpage without an edit here. *)
    @ List.map
        (fun (spelling, behaviour) -> `I (spelling, behaviour))
        Masc_cli_keeper_create.network_mode_behaviours
    @ [ `P
          "Use --create-only to leave an existing Keeper unchanged. The \
           server checks the name as part of the write. With --edit, an \
           explicit create_only=false conflicts with this flag."
      ; `P
          "By default, naming an existing Keeper reconfigures it. Read what the \
           required flags do on that path: --sandbox-profile and \
           --network-mode are sent on every invocation, so they overwrite the \
           existing Keeper's isolation with whatever was typed. --instructions \
           is the opposite -- left blank it is not sent, and the existing text \
           stands. To change only the instructions, restate the profile and \
           the network mode the Keeper already has."
      ; `S Manpage.s_examples
      ; `Pre example
      ]
  in
  let info = Cmd.info "keeper-create" ~doc ~man in
  Cmd.v
    info
    Term.(
      const run
      $ Masc_cli_workspace.base_path
      $ host_flag
      $ port_flag
      $ flags_term
      $ edit_flag
      $ create_only_flag)
