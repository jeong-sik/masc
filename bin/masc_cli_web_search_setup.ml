(* The provider labels, comma separated, for option help. *)
let provider_names =
  String.concat ", " (List.map Web_search_provider.label Web_search_provider.all)

let parse_order raw =
  match Web_search_provider.parse_order raw with
  | Error detail -> Error ("--provider-order " ^ detail)
  | Ok [] ->
    Error
      "--provider-order names no provider. To go back to the default order, use \
       --unset provider-order."
  | Ok (first :: rest) -> Ok (first, rest)

let changes
    ~searxng_url ~provider_order ~timeout_sec ~cache_ttl_sec ~unset =
  let open Result.Syntax in
  let optional parse wrap = function
    | None -> Ok []
    | Some raw -> Result.map (fun parsed -> [ wrap parsed ]) (parse raw)
  in
  let* url =
    optional (fun url -> Ok url) (fun url -> Web_search_setup.Set_searxng_url url) searxng_url
  in
  let* order =
    optional parse_order
      (fun providers -> Web_search_setup.Set_provider_order providers) provider_order
  in
  let* timeout =
    optional (fun seconds -> Ok seconds)
      (fun seconds -> Web_search_setup.Set_timeout_sec seconds) timeout_sec
  in
  let* ttl =
    optional (fun seconds -> Ok seconds)
      (fun seconds -> Web_search_setup.Set_cache_ttl_sec seconds) cache_ttl_sec
  in
  Ok
    (url @ order @ timeout @ ttl
     @ List.map (fun key -> Web_search_setup.Unset key) unset)

let admission_names provider =
  String.concat " or " (Web_search_provider.admission_names provider)

(* What a call to [provider] still lacks: what admits it, then its address.
   SearXNG's address is what admits it, so it is named once. Empty when a call
   can reach the provider. *)
let lacking provider =
  let admission =
    if Web_search_provider.admitted provider then [] else [ admission_names provider ]
  in
  let address =
    match Web_search_provider.configured_address provider with
    | Ok (Some (_ : string)) -> []
    | Ok None | Error (_ : string) -> [ Web_search_provider.address_key provider ]
  in
  admission @ List.filter (fun key -> not (List.mem key admission)) address

let show ~runtime_config_path (observation : Web_search_setup.observation) =
  let settings = observation.Web_search_setup.settings in
  let text = Option.value ~default:"(not set)" in
  Printf.printf "Web search settings in %s\n" runtime_config_path;
  List.iter
    (fun (key, value) -> Printf.printf "  %-15s %s\n" (Web_search_setup.key_name key) value)
    Web_search_setup.
      [ Searxng_url, text (Option.map Url_userinfo.redact settings.searxng_url)
      ; Provider_order, text settings.provider_order
      ; Timeout_sec, text (Option.map string_of_int settings.timeout_sec)
      ; Cache_ttl_sec, text (Option.map (Printf.sprintf "%g") settings.cache_ttl_sec)
      ];
  List.iter
    (fun problem -> Printf.printf "  not loadable: %s\n" problem)
    observation.Web_search_setup.problems;
  print_endline "";
  print_endline "Providers, as this shell and runtime.toml leave them:";
  List.iter
    (fun provider ->
       let note =
         if Web_search_provider.in_default_order provider
         then ""
         else "  (used only when named in provider_order)"
       in
       let status, names =
         match lacking provider with
         | [] -> "ready", admission_names provider
         | _ :: _ as lacked -> "missing", String.concat " and " lacked
       in
       Printf.printf "  %-18s %-8s %s%s\n" (Web_search_provider.label provider) status names
         note)
    Web_search_provider.all;
  print_endline "";
  let plan =
    match Masc.Tool_misc_web_search.provider_plan () with
    | plan -> Ok plan
    | exception Env_config_core.Config_error detail -> Error detail
  in
  (match plan with
   | Error detail -> Printf.printf "Search order now: refused. %s\n" detail
   | Ok [] ->
     print_endline
       "Search order now: (empty). masc_web_search fails until one provider is \
        admitted: an API key, or a SearXNG address."
   | Ok (_ :: _ as plan) -> Printf.printf "Search order now: %s\n" (String.concat ", " plan));
  List.iter
    (fun label ->
       match Option.map lacking (Web_search_provider.of_label label) with
       | Some (_ :: _ as lacked) ->
         Printf.printf
           "  %s is in that order without %s, so every call to it fails.\n"
           label (String.concat " and " lacked)
       | Some [] | None -> ())
    (Result.value plan ~default:[]);
  print_endline
    "SearXNG needs no API key: run an instance and pass its address with --searxng-url.";
  print_endline
    "API keys are read from the environment of the process that starts the server. \
     Export them there; this command does not store them."

(* The file the server reads: the workspace's own [.masc/config]. The settings overlay below is seeded from the same
   resolution, so the file shown, the file written and the state computed are
   one file. *)
let runtime_config_path_of ~base_path =
  let resolution = Config_dir_resolver.resolve_for_base_path ~base_path in
  Filename.concat
    resolution.Config_dir_resolver.config_root.Config_dir_resolver.path
    Config_dir_resolver.runtime_toml_filename

(* The settings the server will read, seeded the way it seeds them, so the
   credential state shown is what a search resolves and not only what this
   shell exports. *)
let seed_process_settings ~base_path =
  match Keeper_runtime_config.load_and_apply ~base_path with
  | Ok _ -> ()
  | Error failure ->
    Printf.eprintf
      "Could not seed the settings into this process, so the state below is the \
       environment only: %s\n"
      (Keeper_runtime_config.load_failure_to_string failure)

type operation =
  | Edit of Web_search_setup.change list
  | Initialize_searxng of string
  | Check_searxng

type initialization_write = Stored | Revision_changed

let observed_searxng_address (observation : Web_search_setup.observation) =
  match observation.problems with
  | problem :: rest -> Error (String.concat "; " (problem :: rest))
  | [] ->
    (match observation.settings.searxng_url with
     | None -> Ok None
     | Some raw -> Web_search_provider.parse_address raw)

let check_searxng_connection ~refuse observation =
  match Result.bind observation observed_searxng_address with
  | Error message -> refuse message
  | Ok url ->
    Masc.Searxng_runtime_dependency.check_connection ~url ()
    |> Yojson.Safe.to_string |> print_endline;
    0

(* Recheck the condition after a confirmed revision conflict. Each writer
   saves only against the source used to decide that the address was unset. *)
let initialize_searxng ~refuse ~observe ~store raw =
  let open Result.Syntax in
  let rec decide ~retry url =
    let* source, observation = observe () in
    let* existing = observed_searxng_address observation in
    match existing with
    | Some address -> Ok ("already_configured", address)
    | None ->
      let* result = store source (Web_search_setup.Set_searxng_url url) in
      (match result with
       | Stored -> Ok ("saved", url)
       | Revision_changed when retry -> decide ~retry:false url
       | Revision_changed ->
         Error "Retry the conditional SearXNG save because runtime.toml changed again.")
  in
  let result =
    let* address = Web_search_provider.parse_address raw in
    match address with
    | None -> Error "A SearXNG address must be an HTTP(S) URL with a host."
    | Some url -> decide ~retry:true url
  in
  match result with
  | Error message -> refuse message
  | Ok (status, address) ->
    print_endline
      (Yojson.Safe.to_string
         (`Assoc
            [ "schema", `String "masc.searxng_initial_address.v1"
            ; "status", `String status
            ; "url", `String address
            ]));
    0

let observe_locally ~runtime_config_path =
  Web_search_setup.observe ~runtime_config_path
  |> Result.map_error Web_search_setup.error_message

let initialize_searxng_locally ~refuse ~runtime_config_path url =
  let observe () =
    observe_locally ~runtime_config_path
    |> Result.map (fun observation -> observation.Web_search_setup.revision, observation)
  in
  let store expected_revision change =
    match Web_search_setup.apply ~runtime_config_path ~expected_revision [ change ] with
    | Ok (_ : string) -> Ok Stored
    | Error Web_search_setup.Configuration_changed -> Ok Revision_changed
    | Error
        (( Web_search_setup.Configuration_unavailable _
         | Web_search_setup.Conflicting_changes _
         | Web_search_setup.Section_invalid _
         | Web_search_setup.Table_not_reachable
         | Web_search_setup.Not_read_back _
         | Web_search_setup.Configuration_rejected _
         | Web_search_setup.Line_edit_refused _ ) as error) ->
      Error (Web_search_setup.error_message error)
  in
  initialize_searxng ~refuse ~observe ~store url

let observe_through_server ~clock server =
  let module Remote = Masc_cli_runtime_config_remote in
  let open Result.Syntax in
  let* source = Remote.fetch ~clock server in
  Web_search_setup.observe_text ~runtime_config_path:source.Remote.path source.Remote.text
  |> Result.map (fun observation -> source, observation)
  |> Result.map_error Web_search_setup.error_message

let initialize_searxng_through_server ~clock ~refuse server url =
  let module Remote = Masc_cli_runtime_config_remote in
  let observe () = observe_through_server ~clock server in
  let store source change =
    let open Result.Syntax in
    let* edited =
      Web_search_setup.edit_text [ change ] source.Remote.text
      |> Result.map_error Web_search_setup.error_message
    in
    match Remote.store_source ~clock server source ~edited with
    | Ok (Remote.Saved _) ->
      prerr_endline "The running server applies the saved SearXNG address when it restarts.";
      Ok Stored
    | Ok Remote.Unchanged -> Error "The SearXNG address edit made no change."
    | Error Remote.Changed_on_server -> Ok Revision_changed
    | Error ((Remote.Not_stored _ | Remote.Unanswered _) as error) ->
      Error (Remote.store_error_message error)
  in
  initialize_searxng ~refuse ~observe ~store url

(* With no server for this workspace, the command writes the file itself. *)
let run_locally ~refuse ~base_path operation =
  let runtime_config_path = runtime_config_path_of ~base_path in
  (* Web search settings are a section of the configuration [masc init] writes,
     so a directory that was never initialized has nowhere to put them. Checked
     by the file's existence, as voice-local-setup does. *)
  if not (Sys.file_exists runtime_config_path) then
    refuse
      (Printf.sprintf
         "No masc workspace at %s: %s does not exist. Run masc init --base-path %s \
          first, then this again."
         base_path runtime_config_path (Filename.quote base_path))
  else
    match operation with
    | Initialize_searxng url -> initialize_searxng_locally ~refuse ~runtime_config_path url
    | Check_searxng ->
      check_searxng_connection ~refuse (observe_locally ~runtime_config_path)
    | Edit changes ->
      (match Web_search_setup.observe ~runtime_config_path with
       | Error error -> refuse (Web_search_setup.error_message error)
       | Ok observation ->
         let written =
           match changes with
           | [] -> Ok None
           | _ :: _ ->
             Web_search_setup.apply ~runtime_config_path
               ~expected_revision:observation.Web_search_setup.revision changes
             |> Result.map Option.some
         in
         (match written with
          | Error error -> refuse (Web_search_setup.error_message error)
          | Ok revision ->
            seed_process_settings ~base_path;
            (match Web_search_setup.observe ~runtime_config_path with
             | Error error ->
               (* The write, if there was one, has already landed. *)
               refuse
                 ((match revision with
                   | Some _ -> "The settings were written, but reading them back failed: "
                   | None -> "")
                  ^ Web_search_setup.error_message error)
             | Ok shown ->
               (match revision with
                | None -> ()
                | Some written_revision ->
                  (* A commit of identical bytes yields the revision that was
                     observed: nothing changed. *)
                  if String.equal written_revision observation.Web_search_setup.revision
                  then print_endline "web search settings already are as requested"
                  else begin
                    print_endline "web search settings are written";
                    print_endline "A running server reads these when it restarts."
                  end;
                  print_endline "");
               show ~runtime_config_path shown;
               0)))

(* RFC-0482 §3.2: the running server is the writer. The state shown is the
   text the server holds after the save. *)
let run_through_server ~clock ~refuse ~base_path server changes =
  let module Remote = Masc_cli_runtime_config_remote in
  match Remote.fetch ~clock server with
  | Error message -> refuse message
  | Ok source ->
    let written =
      match changes with
      | [] -> Ok (None, source.Remote.text)
      | _ :: _ ->
        (match Web_search_setup.edit_text changes source.Remote.text with
         | Error error -> Error (Web_search_setup.error_message error)
         | Ok edited ->
           Result.map (fun saved -> Some saved, edited) (Remote.store ~clock server source ~edited))
    in
    (match written with
     | Error message -> refuse message
     | Ok (saved, text) ->
       seed_process_settings ~base_path;
       (match Web_search_setup.observe_text ~runtime_config_path:source.Remote.path text with
        | Error error -> refuse (Web_search_setup.error_message error)
        | Ok shown ->
          (match saved with
           | None -> ()
           | Some Remote.Unchanged -> print_endline "web search settings already are as requested\n"
           | Some (Remote.Saved _) ->
             print_endline "web search settings are written through the running server";
             print_endline "The running server applies these when it restarts.";
             print_endline "");
          show ~runtime_config_path:source.Remote.path shown;
          0))

(** With every change option absent, writes nothing and prints the state. With
    some, writes them in one commit and then prints the state.

    [searxng_url_if_unset] is used alone and prints a JSON receipt. It checks
    for an address in the source revision the writer commits against. After a
    revision conflict it decides once again from the latest revision.

    [check_searxng] is used alone and checks whether the saved address answers
    a JSON search. It prints [masc.searxng_connection.v1], even if the address
    is unset or unreachable. It does not edit runtime.toml or inspect Docker.

    When the process that holds the lease of [base_path] announces [port] as
    the workspace server and is ready, the state is the text it holds and the
    commit goes through it (RFC-0482 §3.2) using the local-operator session
    kept by [masc login]; a server still starting, a lease holder that does
    not announce [port], or a missing local-operator session writes nothing.
    With nothing holding the lease of [base_path], the file is the one the
    server reads for it.

    The result is the process exit code: [0] when it printed the state, [1]
    when it refused and said why on stderr. *)
let run
    ~base_path ~port ~searxng_url ~searxng_url_if_unset ~check_searxng ~provider_order
    ~timeout_sec ~cache_ttl_sec ~unset =
  let refuse message = prerr_endline message; 1 in
  let operation =
    let open Result.Syntax in
    let* changes =
      changes ~searxng_url ~provider_order ~timeout_sec ~cache_ttl_sec ~unset
    in
    match check_searxng, searxng_url_if_unset, changes with
    | true, None, [] -> Ok Check_searxng
    | true, _, _ -> Error "--check-searxng cannot be combined with changes."
    | false, None, _ -> Ok (Edit changes)
    | false, Some url, [] -> Ok (Initialize_searxng url)
    | false, Some _, _ :: _ ->
      Error "--searxng-url-if-unset cannot be combined with other changes."
  in
  match operation with
  | Error message -> refuse message
  | Ok operation ->
    (match Unix.realpath base_path with
     | exception Unix.Unix_error _ -> run_locally ~refuse ~base_path operation
     | real_base_path ->
       let route =
         Masc_cli_runtime_config_remote.with_client (fun ~clock ->
           match Masc_cli_runtime_config_remote.find_to_save ~clock ~base_path:real_base_path ~port with
           | Error message -> `Refused message
           | Ok Masc_cli_runtime_config_remote.No_server -> `Local
           | Ok (Masc_cli_runtime_config_remote.Running_server server) ->
             `Done
               (match operation with
                | Edit changes -> run_through_server ~clock ~refuse ~base_path server changes
                | Check_searxng ->
                  check_searxng_connection ~refuse
                    (observe_through_server ~clock server |> Result.map snd)
                | Initialize_searxng url -> initialize_searxng_through_server ~clock ~refuse server url))
       in
       (match route with
        | `Refused message -> refuse message
        | `Local -> run_locally ~refuse ~base_path operation
        | `Done code -> code))

open Cmdliner

let cmd =
  let searxng_url =
    Arg.(value & opt (some string) None
         & info [ "searxng-url" ] ~docv:"URL"
             ~doc:"Address of a SearXNG instance, http or https with a host. Written as \
                   web_search.searxng_url, which also admits the searxng provider.")
  in
  let searxng_url_if_unset =
    Arg.(value & opt (some string) None
         & info [ "searxng-url-if-unset" ] ~docv:"URL"
             ~doc:"Save this SearXNG address only if the workspace has none. Use on its \
                   own. Prints a JSON receipt with the address kept or saved.")
  in
  let check_searxng =
    Arg.(value & flag & info [ "check-searxng" ]
          ~doc:"Print the saved SearXNG address and its JSON search status. Use without change options.")
  in
  let provider_order =
    Arg.(value & opt (some string) None
         & info [ "provider-order" ] ~docv:"NAMES"
             ~doc:("Comma separated providers to use, in order; no other is tried. A \
                    provider named here without what admits it, its API key or SearXNG's \
                    address, fails on every call, because only the default order filters \
                    by that. Any of: " ^ provider_names ^ "."))
  in
  let timeout_sec =
    Arg.(value & opt (some int) None
         & info [ "timeout-sec" ] ~docv:"SECONDS" ~doc:"Request timeout, 1 to 60.")
  in
  let cache_ttl_sec =
    Arg.(value & opt (some float) None
         & info [ "cache-ttl-sec" ] ~docv:"SECONDS"
             ~doc:"How long a result is reused, 0 or more.")
  in
  let unset =
    let dashed key = String.map (function '_' -> '-' | c -> c) (Web_search_setup.key_name key) in
    Arg.(value
         & opt_all (enum (List.map (fun key -> dashed key, key) Web_search_setup.all_of_key)) []
         & info [ "unset" ] ~docv:"KEY"
             ~doc:"Remove this key so its default applies again. Repeat for several.")
  in
  Cmd.v
    (Cmd.info
       "web-search-setup"
       ~doc:"Show what each web search provider needs and write the [web_search] settings."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "With no option it writes nothing and prints each provider's state, the \
              search order a call would use now, and the variable to export for a \
              provider that is missing."
         ; `P
             "Writes only the [web_search] section of runtime.toml, keeping comments \
              and other tables as they are. While a server holds this workspace and \
              announces the port, the section is saved through that server; with nothing \
              holding the workspace the command writes the file itself; any other holder \
              stops the command. An API key is never written: it is read from the \
              environment of the process that starts the server."
         ])
    Term.(
      const (fun base_path port searxng_url searxng_url_if_unset check_searxng provider_order
                 timeout_sec cache_ttl_sec unset ->
        run ~base_path ~port
          ~searxng_url ~searxng_url_if_unset ~check_searxng ~provider_order
          ~timeout_sec ~cache_ttl_sec ~unset)
      $ Masc_cli_workspace.base_path
      $ Masc_cli_workspace.port
      $ searxng_url
      $ searxng_url_if_unset
      $ check_searxng
      $ provider_order
      $ timeout_sec
      $ cache_ttl_sec
      $ unset)
