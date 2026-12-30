(* Exercise the installed recipe, including its four real endpoint filters.
   A sender delivers the same workflow event to each configured endpoint. *)
open Alcotest
open Masc

module Ingress = Lane_webhook_ingress
module Store = Lane_webhook_ingress_store
module Edit = Lane_addon_binding_edit

let write = Lane_webhook_ingress_cases.write
let ok = Lane_webhook_ingress_cases.ok
let installation_id = "ci-runs"
let key binding = "isolated-ci-fixture-signature-key-" ^ binding
let reviewer = "reviewer-a"
let builder = "builder-a"
let coordinator = "on-call"

let install_patch ~base_path =
  let root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let select_group group keeper =
    write (Filename.concat root ("groups/" ^ group ^ ".toml"))
      (Printf.sprintf "[group]\nname=%S\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n" group);
    write (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper)
      (Printf.sprintf "[keeper]\nname=%S\ngroup=%S\ninstructions=\"inspect\"\n" keeper group)
  in
  select_group "inspectors" reviewer;
  select_group "builders" builder;
  Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None coordinator;
  let addr name = Patchbay_first_class.parse_module_addr name |> ok Fun.id in
  let replace name occupant patch =
    Patchbay_reseat.reseat ~seat:(addr name) ~occupant:(addr occupant) patch
    |> ok Patchbay_reseat.refusal_to_string
  in
  let template =
    (Patchbay_templates.shipped ()).templates
    |> List.find (fun (t : Patchbay_templates.template) -> t.patch.id = "ci-review")
  in
  check bool "enabling the patch requires a decision" false template.patch.enabled;
  let patch =
    template.patch
    |> replace "group:reviewers" "group:inspectors"
    |> replace "keeper:coordinator" ("keeper:" ^ coordinator)
  in
  write (Filename.concat root "patches/ci-review.toml")
    (Patchbay_toml.to_toml_string { patch with enabled = true })

let install_lane ~config ~base_path ~directory =
  let packages = Config_dir_resolver.packages_dir ~base_path in
  let package = Lane_addon_carried.Webhook in
  ignore (Lane_addon_carried.install ~packages package
          |> ok (Lane_addon_carried.install_error_to_string package));
  let source_path = Filename.concat directory "ci-runs.toml" in
  let source_text =
    In_channel.with_open_bin
      (Masc_test_deps.source_path "docs/examples/lane-addons/ci-runs.toml")
      In_channel.input_all
  in
  let declaration =
    Lane_addon_config.load_source ~packages ~manifest_scope:(Declared_authority base_path)
      ~source_path ~source_text |> ok Fun.id
  in
  check bool "copying the installation does not start a worker" false declaration.enabled;
  let bindings = List.map (fun (hook : Lane_webhook_config.t) ->
      let path = List.fold_left Filename.concat (Workspace.masc_dir config)
          [Keeper_secret_projection.secrets_dirname; Common.webhook_installation_keys_dirname;
           installation_id; hook.id; hook.secret_name] in
      write path (key hook.id);
      Unix.chmod path 0o600;
      hook.id) declaration.webhooks in
  write source_path (Edit.edit source_text (Edit.Set_enabled {enabled = true})
                     |> ok Edit.refusal_message);
  bindings

let payload ?(repository = "example/project") ?(path = ".github/workflows/verify.yml")
    ?(event = "pull_request") ?(status = "completed") ?(attempt = 1) conclusion =
  `Assoc
    [ "action", `String "completed"
    ; "repository", `Assoc ["full_name", `String repository]
    ; "workflow", `Assoc ["path", `String path]
    ; "workflow_run", `Assoc
        [ "id", `Int 581
        ; "run_attempt", `Int attempt
        ; "head_sha", `String (String.make 40 'a')
        ; "event", `String event
        ; "status", `String status
        ; "conclusion", `String conclusion
        ]
    ]
  |> Yojson.Safe.to_string

let post ~config ~binding_id ~delivery ~body ~signing_key =
  let signature = Digestif.SHA256.(to_hex (hmac_string ~key:signing_key body)) in
  let headers =
    [ "X-GitHub-Event", "workflow_run"
    ; "X-GitHub-Delivery", delivery
    ; "X-Hub-Signature-256", "sha256=" ^ signature
    ]
  in
  Ingress.accept_http ~config ~installation_id ~binding_id ~headers ~body

let route ~config ~base_path ~await bindings =
  let deliver delivery body =
    List.filter_map (fun binding_id ->
        match post ~config ~binding_id ~delivery ~body ~signing_key:(key binding_id) with
        | Ok (Ingress.Event_retained {handoff = Store.Offer; event_id; _}) -> Some event_id
        | Ok (Event_retained {handoff = Keep; _}) -> None
        | Ok (Slack_acknowledged _ | Slack_ssl_check | Challenge_response _) ->
            fail "expected a GitHub delivery"
        | Error _ -> failf "could not receive %s on %s" delivery binding_id)
      bindings
  in
  let transfer delivery body =
    match deliver delivery body with
    | [id] -> id
    | [] | _ :: _ :: _ -> failf "expected one route for %s" delivery
  in
  let first = payload "success" in
  check bool "another endpoint's key cannot publish a pass" true
    (post ~config ~binding_id:"success" ~delivery:"wrong-key" ~body:first
       ~signing_key:(key "failure") = Error Ingress.Authentication_failed);
  List.iter (fun (id,body) ->
      check (list string) id [] (deliver id body))
    [ "other-repo", payload ~repository:"example/elsewhere" "success"
    ; "other-workflow", payload ~path:".github/workflows/stats.yml" "success"
    ; "unrelated-trigger", payload ~event:"push" "success"
    ; "incomplete", payload ~status:"in_progress" "success"
    ; "bad-attempt", payload ~attempt:0 "success"
    ; "no-verdict", payload "neutral"
    ];
  let pass = transfer "passed" first in
  check string "redelivery names the original receipt" pass (transfer "passed" first);
  let failed = transfer "failed" (payload ~attempt:2 "failure") in
  let timeout = transfer "timeout" (payload ~attempt:3 "timed_out") in
  let cancelled = transfer "cancelled" (payload ~attempt:4 "cancelled") in
  let queued keeper_name =
    Masc_test_deps.queued_patchbay_events ~base_path ~keeper_name
    |> List.map (fun (id, _, _) -> id)
    |> List.sort String.compare
  in
  await (fun () -> List.mem cancelled (queued coordinator));
  check (list string) "only the matching pass reaches the reseated group" [pass] (queued reviewer);
  check (list string) "rerun failures reach one builder" [failed] (queued builder);
  check (list string) "indeterminate results reach the selected Keeper"
    (List.sort String.compare [timeout; cancelled]) (queued coordinator);
  let evidence keeper =
    Ingress.read_evidence ~config ~access:(Keeper keeper) ~event_id:failed |> ok Fun.id
  in
  check bool "the first recipient has no grant for the rerun" true (Option.is_none (evidence reviewer));
  match evidence builder with
  | None -> fail "the builder needs the rerun's evidence to compare it with the current head"
  | Some receipt ->
      let body = Yojson.Safe.Util.member "payload" receipt in
      check bool "the builder can read the commit, run ID and attempt together" true
        (Yojson.Safe.equal (Yojson.Safe.from_string (payload ~attempt:2 "failure")) body)

let check_installed ~await ~reconcile clock config directory base_path =
  ignore (Workspace.init config ~agent_name:None);
  Masc_test_rbac_fixture.with_fixture ~base_path
    ~operator_keepers:[reviewer; builder; coordinator] @@ fun _accounts ->
  install_patch ~base_path;
  let bindings = install_lane ~config ~base_path ~directory in
  ignore (reconcile config directory);
  await clock (fun () -> Result.is_ok
     (Lane_webhook_binding.resolve_inbound ~config ~installation_id ~binding_id:"success"));
  route ~config ~base_path ~await:(await clock) bindings
