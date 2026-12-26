open Alcotest
open Masc

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () -> Unix.putenv key (Option.value previous ~default:""))
    f
;;

(* Recursive, not [Unix.rmdir]: once any test in this binary has installed the
   process-global Eio fs (the persist round-trip below), later contexts can
   materialize files under their base, and an empty-dir-only cleanup fails the
   wrong test. *)
(* The preflight probes the build a docker keeper's [sandbox_image] names in
   the host catalog, so every context promotes one for each shipped name. *)
let catalog_images =
  [ "base", "masc-sandbox-base:test"
  ; "ocaml", "masc-sandbox-ocaml:t1"
  ]

let with_test_context f =
  let base = Filename.temp_file "keeper-turn-up-args-" "" in
  Sys.remove base;
  Unix.mkdir base 0o755;
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base)
    (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      Masc_test_deps.write_sandbox_image_catalog ~base_path:base catalog_images;
      let ctx : _ Keeper_types_profile.context =
        { config = Workspace.default_config base
        ; agent_name = "test-agent"
        ; sw
        ; clock = Eio.Stdenv.clock env
        ; proc_mgr = None
        ; net = None
        ; publication_recovery_provider =
            Masc_test_deps.non_runtime_publication_recovery_provider
        }
      in
      f ctx)

(* Every case below is about some other argument, and [parse] refuses a call
   that states no [sandbox_profile], so the fixture states one rather than
   leaving it out. That the argument is required at all is pinned once, by
   [test_parse_requires_a_sandbox_profile], instead of being restated in each
   case. *)
(* This suite runs on hosts without a Docker daemon, and the profile the
   fixture states is [docker], so [parse] would otherwise shell out to
   [docker info] on every case. [None] is what the real probe answers when
   the preflight master switch is off. The cases that pin the probe itself
   pass their own. *)
let no_daemon_in_this_suite ~image:_ ~timeout_sec:_ () = None

let parse_stating_a_profile ctx json =
  let json =
    match json with
    | `Assoc fields when not (List.mem_assoc "sandbox_profile" fields) ->
      let image =
        if List.mem_assoc "sandbox_image" fields then []
        else [ "sandbox_image", `String "base" ]
      in
      `Assoc (fields @ ("sandbox_profile", `String "docker") :: image)
    | other -> other
  in
  Keeper_turn_up_args.parse ~docker_preflight:no_daemon_in_this_suite ctx json
;;

(* Unlike [with_test_context], persist writes the keeper TOML under the
   base, so cleanup must be recursive. *)
let with_persisting_context f =
  let base = Filename.temp_file "keeper-turn-up-persist-" "" in
  Sys.remove base;
  Unix.mkdir base 0o755;
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base)
    (fun () ->
      Eio_main.run @@ fun env ->
      if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.run @@ fun sw ->
      Masc_test_deps.write_sandbox_image_catalog ~base_path:base catalog_images;
      let ctx : _ Keeper_types_profile.context =
        { config = Workspace.default_config base
        ; agent_name = "test-agent"
        ; sw
        ; clock = Eio.Stdenv.clock env
        ; proc_mgr = None
        ; net = None
        ; publication_recovery_provider =
            Masc_test_deps.non_runtime_publication_recovery_provider
        }
      in
      f ctx)

let current_revision_exn config keeper_name =
  match
    Keeper_turn_up_config_persistence.current_config_revision ~config ~keeper_name
  with
  | Ok revision -> revision
  | Error error -> failf "current revision: %s" error

let missing_config_revision :
    Keeper_turn_up_config_persistence.config_revision =
  { manifest = Keeper_turn_up_config_persistence.Missing
  ; runtime_assignment = Runtime_config_projection.Runtime_config_missing
  }

let contains needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  scan 0
