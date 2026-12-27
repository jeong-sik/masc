(** The registry's advertised default must be the value a fresh runtime uses.

    [Keeper_runtime_setting_registry] restates each setting's default as a
    display string, separately from the module that resolves it. Nothing
    compared the two, and both copies drifted:

    - [MASC_WEB_SEARCH_CACHE_TTL_SEC] was raised from 30 s to 900 s in
      [Env_config_runtime] (the 30 s window expired before a keeper research
      loop could repeat a query inside one turn). The registry kept
      advertising 30.0, so the operator surface named a third of a minute for
      a cache that holds fifteen.
    - [KeeperKeepalive.interval_sec]'s own doc comment said "Default: 30"
      against a resolved 300 — the constant it calls "the foundational timing
      constant" for every keeper cycle, off by 10x.

    These compare the registry row against the module that owns the value, so
    a change to one side without the other fails here rather than reaching an
    operator reading the settings surface.

    A row whose default is [Shipped key] is checked without being listed. A
    row that still restates a literal is not checked here; #57307 moves the
    remaining literals into the shipped file. *)

open Alcotest
module Registry = Keeper_runtime_setting_registry

let find env_name =
  match
    List.find_opt
      (fun (s : Registry.setting) -> String.equal s.env_name env_name)
      Registry.all
  with
  | Some setting -> setting
  | None -> failf "%s is absent from Keeper_runtime_setting_registry.all" env_name
;;

(* Read as the registry displays it: the advertised string, not a parse of it.
   A row that displays "30.0" for a 900.0 value is wrong however it parses. *)
let check_display env_name ~owner =
  let declared = Registry.default_display (find env_name) in
  check string (env_name ^ " default matches its owner") owner declared
;;

(* The OTel endpoint row shows "(none)" while export is off, as it is by
   default: its reader reports the collector in use, and there is none.
   test_otel_config checks that export turned on uses the shipped
   collector. *)
let shown_only_while_another_row_is_on = [ Env_config_runtime.Otel.endpoint_env ]

(* The web-search cache TTL is the row that drifted. A row whose default is
   [Shipped key] now reads it from the runtime.toml this build carries, the
   file its reader falls back to. The row names its own key there instead of
   restating a number, and with nothing set its reader returns what the row
   advertises, so a reader whose own fallback leaves the file's value fails
   here. The test process supplies no boot override, and clears the sandbox
   preflight override exported by test/dune below. *)
let test_every_shipped_default_is_what_its_reader_returns () =
  let shipped =
    List.filter_map
      (fun (row : Registry.setting) ->
         match row.default with
         | Registry.Shipped key -> Some (row, key)
         | Registry.Shown (_ : Setting_display.t) -> None)
      Registry.all
  in
  check bool "some rows take their default from the shipped file" true (shipped <> []);
  let preflight_env = Env_config_sandbox.Preflight.enabled_env in
  let previous_preflight_env = Sys.getenv_opt preflight_env in
  (* test/dune exports MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED=false for
     sandbox-less unit tests. Setting it to "" makes Env_config_core.get_bool_opt
     treat it as unset so this test observes the shipped runtime.toml default. *)
  Fun.protect
    ~finally:(fun () ->
      match previous_preflight_env with
      | Some value -> Unix.putenv preflight_env value
      | None -> Unix.unsetenv preflight_env)
    (fun () ->
      Unix.putenv preflight_env "";
      List.iter
        (fun ((row : Registry.setting), key) ->
           check
             (option string)
             (row.env_name ^ " names its own key in the shipped file")
             (Some key)
             (Registry.toml_key_opt row);
           if not (List.exists (String.equal row.env_name) shown_only_while_another_row_is_on)
           then check_display row.env_name ~owner:(Registry.effective_value row))
        shipped)
;;

let () =
  run
    "Setting registry default parity"
    [ ( "owner_parity"
      , [ test_case
            "every shipped default is what its reader returns"
            `Quick
            test_every_shipped_default_is_what_its_reader_returns
        ] )
    ]
;;
