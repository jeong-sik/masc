(* Exercise the installed recipe, including its three real endpoint filters.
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
let selected_repo = "studio/mobile"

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

(* The Dashboard submits replace_webhook for an existing card. Run that
   edit on the shipped declaration before routing any real fixture events. *)
let select_repository source_text (hook : Lane_webhook_config.t) =
  let fields = Lane_webhook_config.to_json hook |> Yojson.Safe.Util.to_assoc in
  let update = function
    | (("/repository/full_name" | "/workflow_run/head_repository/full_name") as key), _ ->
      key, `String selected_repo
    | field -> field
  in
  let conditions = List.assoc "deliver_when" fields |> Yojson.Safe.Util.to_assoc in
  let fields =
    ("deliver_when", `Assoc (List.map update conditions))
    :: List.remove_assoc "deliver_when" (List.remove_assoc "id" fields)
  in
  let request =
    `Assoc [ "source_text", `String source_text
           ; "change", `Assoc [ "kind", `String "replace_webhook"
                              ; "webhook_id", `String hook.id
                              ; "fields", `Assoc fields ] ]
  in
  let edit = Edit.request_of_json request |> ok Edit.refusal_message in
  Edit.edit edit.source_text edit.change |> ok Edit.refusal_message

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
  let source_text = List.fold_left select_repository source_text declaration.webhooks in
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

let payload ?(repository = selected_repo) ?(head_repo = Some selected_repo)
    ?(path = ".github/workflows/verify.yml") ?(action = "completed")
    ?(event = "pull_request") ?(status = "completed") ?(attempt = 1) ?(run = 581)
    ?(sha = String.make 40 'a') conclusion =
  let head_repository = match head_repo with
    | Some name -> `Assoc ["full_name", `String name]
    | None -> `Null
  in
  `Assoc
    [ "action", `String action
    ; "repository", `Assoc ["full_name", `String repository]
    ; "workflow", `Assoc ["path", `String path]
    ; "workflow_run", `Assoc
        [ "id", `Int run
        ; "run_attempt", `Int attempt
        ; "head_sha", `String sha
        ; "head_repository", head_repository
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
    ; "before-edit", payload ~repository:"example/project"
        ~head_repo:(Some "example/project") "success"
    ; "fork-pass", payload ~head_repo:(Some "outside/fork") "success"
    ; "fork-failure", payload ~head_repo:(Some "outside/fork") "failure"
    ; "fork-attention", payload ~head_repo:(Some "outside/fork") "action_required"
    ; "missing-head", payload ~head_repo:None "success"
    ; "other-workflow", payload ~path:".github/workflows/stats.yml" "success"
    ; "unrelated-trigger", payload ~event:"push" "success"
    ; "not-completed", payload ~action:"requested" "success"
    ; "incomplete", payload ~status:"in_progress" "success"
    ; "bad-run", payload ~run:0 "success"
    ; "bad-attempt", payload ~attempt:0 "success"
    ; "no-verdict", payload "neutral"
    ; "skip", payload "skipped"
    ; "stale", payload "stale"
    ; "new-conclusion", payload "unrecognized"
    ];
  let pass = transfer "passed" first in
  check string "redelivery names the original receipt" pass (transfer "passed" first);
  let failed = transfer "failed" (payload ~attempt:2 "failure") in
  let timeout = transfer "timeout" (payload ~attempt:3 "timed_out") in
  let cancelled = transfer "cancelled" (payload ~attempt:4 "cancelled") in
  let approval = transfer "attention" (payload ~attempt:5 "action_required") in
  let startup = transfer "startup" (payload ~attempt:6 "startup_failure") in
  (* A different delivery of an older run is still evidence for that run.
     The static wiring does not certify the current PR's head. *)
  let previous = payload ~run:580 ~sha:(String.make 40 'b') "failure" in
  let older = transfer "previous" previous in
  let attention = List.sort String.compare [timeout; cancelled; approval; startup] in
  let queued keeper_name =
    Masc_test_deps.queued_patchbay_events ~base_path ~keeper_name
    |> List.map (fun (id, _, _) -> id)
    |> List.sort String.compare
  in
  await (fun () ->
    List.mem pass (queued reviewer)
    && List.for_all (fun id -> List.mem id (queued builder)) [failed; older]
    && List.for_all (fun id -> List.mem id (queued coordinator)) attention);
  check (list string) "only the matching pass reaches the reseated group" [pass] (queued reviewer);
  check (list string) "a rerun and a previous head reach the builder as distinct events"
    (List.sort String.compare [failed; older]) (queued builder);
  check (list string) "indeterminate results reach the selected Keeper"
    attention (queued coordinator);
  let evidence keeper event_id =
    Ingress.read_evidence ~config ~access:(Keeper keeper) ~event_id |> ok Fun.id
  in
  check bool "the first recipient has no grant for the rerun" true
    (Option.is_none (evidence reviewer failed));
  List.iter (fun (id, expected) ->
    match evidence builder id with
    | None -> fail "the builder needs the evidence to compare it with the current head"
    | Some receipt ->
        let body = Yojson.Safe.Util.member "payload" receipt in
        check bool "the builder can read the commit, run ID and attempt together" true
          (Yojson.Safe.equal (Yojson.Safe.from_string expected) body))
    [failed, payload ~attempt:2 "failure"; older, previous]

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
