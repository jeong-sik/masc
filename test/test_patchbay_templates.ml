(** The patch templates this masc build ships
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.9).

    Every template reads and saves as a patch does, ships turned off, and
    dispatches every cable in the routing engine from real producer inputs.
    masc reads templates from the binary instead of seeding them into a
    workspace, and Query.patchbay offers them. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer
module Patchbay_templates = Masc.Patchbay_templates

let shipped = Patchbay_templates.shipped ()

let refusal_to_string (r : Patchbay_toml.refused_patch) =
  Printf.sprintf "%s (%s): %s" r.id_or_file
    (Patchbay_toml.refused_reason_to_string r.reason)
    r.detail

(* A refusal names a file by its path and a template by its id. *)
let refusal_key : Patchbay_templates.refusal -> string = function
  | Patchbay_templates.Invalid_file_name { file; detail = _ } ->
      "file " ^ file
  | Patchbay_templates.Unreadable { template_id } ->
      "unreadable " ^ FC.slug_to_string template_id
  | Patchbay_templates.Unparsable { template_id; error } ->
      Printf.sprintf "%s %s"
        (Patchbay_toml.refused_reason_to_string
           (Patchbay_toml.refused_reason_of_parse_error error))
        (FC.slug_to_string template_id)

let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | st ->
      if st.Unix.st_kind = Unix.S_DIR then (
        Array.iter (fun entry -> rm_rf (Filename.concat path entry)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path

let with_temp_dir fn =
  let dir = Filename.temp_dir "masc_patchbay_templates_test_" "" in
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> fn dir)

let test_fusion_template_refusals () =
  let snapshot enabled = Fusion_config.of_toml (Otoml.Parser.from_string
    (Printf.sprintf {|[fusion]
enabled=%b
default_preset="custom"
[fusion.presets.custom]
panel=["one"]
panel_system_prompt="panel"
judge="judge"
judge_system_prompt="judge"
|} enabled)) |> Result.map_error (fun errors ->
      String.concat ", " (List.map Fusion_config.config_error_message errors)) in
  let refused = { Patchbay_toml.id_or_file="custom"; reason=Refused_duplicate_id;
    detail="duplicate template id fusion-custom" } in
  let templates, refusals = Patchbay_templates.fusion ~reserved:["fusion-custom"] (snapshot true) in
  Alcotest.(check int) "reserved id cannot silently overwrite a template" 0 (List.length templates);
  Alcotest.(check (list string)) "conflicting identity and template" [refusal_to_string refused]
    (List.map refusal_to_string refusals);
  let disabled, errors = Patchbay_templates.fusion ~reserved:[] (snapshot false) in
  Alcotest.(check (pair int int)) "disabled policy installs no template" (0,0)
    (List.length disabled, List.length errors);
  let broken, errors = Patchbay_templates.fusion ~reserved:[] (Error "unreadable policy") in
  Alcotest.(check int) "a bad policy offers no seats" 0 (List.length broken);
  Alcotest.(check (list string)) "the reason survives" ["unreadable policy"]
    (List.map (fun (e : Patchbay_toml.refused_patch) -> e.detail) errors)

let test_fusion_profiles_preserve_configured_names () =
  let profile name = Printf.sprintf {|[fusion.presets."%s"]
panel=["dialect"]
panel_system_prompt="Panel lens."
judge="arbiter"
judge_system_prompt="Judge lens."
|} name in
  let names = ["Build.QA"; "Build QA"; "build-qa"] in
  let config = "[fusion]\nenabled=true\ndefault_preset=\"Build.QA\"\n" ^ String.concat "\n" (List.map profile names) in
  let policy = match Fusion_config.of_toml (Otoml.Parser.from_string config) with
    | Ok value -> value
    | Error errors -> Alcotest.fail (String.concat ", " (List.map Fusion_config.config_error_message errors)) in
  let docs, refused = Patchbay_templates.fusion ~reserved:[] (Ok policy) in
  Alcotest.(check (list string)) "all valid names are addressable" [] (List.map refusal_to_string refused);
  Alcotest.(check int) "non-colliding template selectors" 3
    (List.length (List.sort_uniq String.compare (List.map (fun (d : Patchbay_toml.patch_doc) -> d.id) docs)));
  List.iter (fun name ->
    let doc = List.find (fun (d : Patchbay_toml.patch_doc) -> d.name = "Fusion · " ^ name) docs in
    match Patchbay_fusion_wiring.presets ~utilities:doc.utilities with
    | [address] ->
        (match Patchbay_fusion_wiring.resolve_profile ~policy address with
         | Error error -> Alcotest.fail error
         | Ok selected -> Alcotest.(check string) "same policy identity" name
              (Fusion_policy.Validated_preset.preset selected).name)
    | [] | _ :: _ :: _ -> Alcotest.fail "expected one bound Fusion profile") names

let test_every_template_reads () =
  List.iter
    (fun r ->
      Alcotest.failf "template refused: %s"
        (refusal_to_string (Patchbay_templates.to_refused_patch r)))
    shipped.refused;
  Alcotest.(check bool)
    "this build ships a template" true (shipped.templates <> [])

(* Saving runs the checks a patch gets before it lands: id, name, authority,
   graph and a canonical round trip. The saved file reads back as the
   template. *)
let test_every_template_saves_as_a_patch () =
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      with_temp_dir (fun config_root ->
          (match
             Patchbay_toml.save_atomic ~config_root
               ~caller:Patchbay_toml.Operator ~existing:None template
           with
          | Ok () -> ()
          | Error (Patchbay_toml.Save_rejected detail)
          | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
              Alcotest.failf "%s does not save: %s" template.id detail
          | Error (Patchbay_toml.Save_unproduced_cables errs) ->
              Alcotest.failf "%s has unproduced cables: %s" template.id
                (errs
                |> List.map Patchbay_toml.unproduced_cable_to_string
                |> String.concat "; "));
          let scan = Patchbay_toml.scan_dir ~config_root in
          List.iter
            (fun r ->
              Alcotest.failf "saved %s is refused: %s" template.id
                (refusal_to_string r))
            scan.refused_patches;
          if scan.active_patches <> [ template ] then
            Alcotest.failf "%s reads back as:\n%s" template.id
              (String.concat "\n"
                 (List.map Patchbay_toml.to_toml_string scan.active_patches))))
    shipped.templates

(* A template names roles, not the modules of a workspace. *)
let test_every_template_ships_turned_off () =
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      Alcotest.(check bool) (template.id ^ " is enabled") false template.enabled)
    shipped.templates

(* A copy seeded into a workspace's config root would sit where nothing reads
   it. *)
let test_templates_are_read_in_place () =
  Alcotest.(check bool)
    "the directory is not seeded" false
    (Common.seeds_into_fresh_config_root Common.patch_templates_dirname);
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      let rel =
        Printf.sprintf "%s/%s.toml" Common.patch_templates_dirname template.id
      in
      Alcotest.(check bool)
        (rel ^ " is not seeded") false
        (Common.seeds_into_fresh_config_root rel))
    shipped.templates

let test_scan_reports_what_it_cannot_offer () =
  let cable_a target =
    Printf.sprintf
      "[[cables]]\nid = \"a\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:%s.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      target
  in
  (* Two cables named [a]: the file reads, and the graph check refuses it. *)
  let graph = "[patch]\nname = \"graph\"\n\n" ^ cable_a "k1" ^ "\n" ^ cable_a "k2" in
  let contents =
    [
      ("patch-templates/ok.toml", "[patch]\nname = \"ok\"\n");
      ("patch-templates/Bad_Name.toml", "[patch]\nname = \"bad\"\n");
      ("patch-templates/nested/deep.toml", "[patch]\nname = \"deep\"\n");
      ("patch-templates/broken.toml", "[patch\n");
      ("patch-templates/empty.toml", "");
      ("patch-templates/graph.toml", graph);
      ("patch-templates/notes.md", "not a template");
      ("patches/saved.toml", "[patch]\nname = \"saved\"\n");
      ("runtime.toml", "");
    ]
  in
  let files = "patch-templates/gone.toml" :: List.map fst contents in
  let scan =
    Patchbay_templates.scan ~files ~read:(fun rel -> List.assoc_opt rel contents)
  in
  Alcotest.(check (list string))
    "offered" [ "ok" ]
    (List.map (fun (d : Patchbay_toml.patch_doc) -> d.id) scan.templates);
  Alcotest.(check (list string))
    "refused"
    [
      "file patch-templates/Bad_Name.toml";
      "invalid_toml broken";
      "invalid_schema empty";
      "unreadable gone";
      "invalid_graph graph";
      "file patch-templates/nested/deep.toml";
      "file patch-templates/notes.md";
    ]
    (List.map refusal_key scan.refused);
  (* The details the parser and the id check give, so a detail that went to
     the wrong refusal shows. *)
  let parse_detail id content =
    match Patchbay_toml.parse_toml ~id content with
    | Error error -> Patchbay_toml.parse_error_to_string error
    | Ok (_ : Patchbay_toml.patch_doc) -> Alcotest.failf "%s parses" id
  in
  let id_detail raw =
    match Patchbay_toml.validate_patch_id raw with
    | Error detail -> detail
    | Ok (_ : string) -> Alcotest.failf "%s is a patch id" raw
  in
  Alcotest.(check (list (triple string string string)))
    "listed as"
    [
      ("patch-templates/Bad_Name.toml", "invalid_filename", id_detail "Bad_Name");
      ("broken", "invalid_toml", parse_detail "broken" "[patch\n");
      ("empty", "invalid_schema", parse_detail "empty" "");
      ("gone", "io_error", "config/patch-templates/gone.toml is not in this build");
      ("graph", "invalid_graph", parse_detail "graph" graph);
      ( "patch-templates/nested/deep.toml",
        "invalid_filename",
        id_detail "nested/deep" );
      ("patch-templates/notes.md", "invalid_filename", "a patch template is a .toml file");
    ]
    (List.map
       (fun refusal ->
         let (r : Patchbay_toml.refused_patch) =
           Patchbay_templates.to_refused_patch refusal
         in
         (r.id_or_file, Patchbay_toml.refused_reason_to_string r.reason, r.detail))
       scan.refused);
  let in_folder =
    List.filter
      (String.starts_with ~prefix:(Common.patch_templates_dirname ^ "/"))
      files
  in
  Alcotest.(check int)
    "every file in the folder is offered or refused" (List.length in_folder)
    (List.length scan.templates + List.length scan.refused)

let test_scan_sorts_templates_by_id () =
  let contents =
    [
      ("patch-templates/b.toml", "[patch]\nname = \"b\"\n");
      ("patch-templates/a-b.toml", "[patch]\nname = \"a-b\"\n");
      ("patch-templates/a.toml", "[patch]\nname = \"a\"\n");
    ]
  in
  let scan =
    Patchbay_templates.scan ~files:(List.map fst contents)
      ~read:(fun rel -> List.assoc_opt rel contents)
  in
  Alcotest.(check (list string))
    "offered" [ "a"; "a-b"; "b" ]
    (List.map (fun (d : Patchbay_toml.patch_doc) -> d.id) scan.templates)

(* make-and-review, run under the role names it ships with. *)

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

(* It ships turned off. A person names the modules and turns it on; here the
   role names stay. *)
let make_and_review () =
  match
    List.find_opt
      (fun (d : Patchbay_toml.patch_doc) -> String.equal d.id "make-and-review")
      shipped.templates
  with
  | Some doc -> { doc with Patchbay_toml.enabled = true }
  | None -> Alcotest.fail "make-and-review is not shipped"

(* One worker idle and one busy. The coordinator is in no group. *)
let rosters : Patchbay_engine.group_roster list =
  [
    {
      group_id = slug "workers";
      members =
        [ ("w1", Patchbay_engine.Member_idle); ("w2", Patchbay_engine.Member_busy) ];
    };
  ]

let created ?created_by task_id =
  P.Task_moved
    {
      event_id = "ev-" ^ task_id;
      task_id;
      move = P.Created;
      goal_ids = [];
      revision_digest = "created:" ^ task_id;
      actor = created_by;
    }

let verdict ~producer ~verification_id verdict =
  P.Verdict_given
    {
      event_id = "ev-" ^ verification_id;
      task_id = "task-1";
      verification_id;
      verdict;
      goal_ids = [];
      producer = Some producer;
      actor = Some "verifier-run";
    }

(* Where the patch sends [producer]'s envelope, each with its cable: a Keeper
   it wakes, or a group it leaves the envelope with until a member is idle. *)
let step ?(rosters = rosters) state producer =
  let state, effects =
    Patchbay_engine.step_trigger ~patches:[ make_and_review () ]
      ~eval_gate:(fun (_ : S.gate_condition) -> true)
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      state (P.envelope producer)
  in
  ( state,
    List.map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; cable_id; _ } ->
            (keeper_name, cable_id)
        | Patchbay_engine.Enqueued_group_inbox item ->
            ( FC.module_addr_to_string
                (FC.Mod_group item.Patchbay_engine.group_id),
              item.Patchbay_engine.cable_id )
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            Alcotest.fail "make-and-review only reaches Keepers and groups")
      effects )

let woken = Alcotest.(list (pair string string))
let coordinator = [ ("coordinator", "approved-to-coordinator") ]

let test_approval_wakes_the_coordinator () =
  let _, woke =
    step Patchbay_engine.empty_state
      (verdict ~producer:"w1" ~verification_id:"vrf-1" S.Verdict_approved)
  in
  Alcotest.check woken "woken" coordinator woke

(* The verifier's own delivery returns a rejection to the worker that
   submitted (lib/completion_authority_wakeup.mli). A cable here would wake
   that worker twice. *)
let test_rejection_wakes_no_one_through_the_patch () =
  let _, woke =
    step Patchbay_engine.empty_state
      (verdict ~producer:"w1" ~verification_id:"vrf-1" S.Verdict_rejected)
  in
  Alcotest.check woken "woken" [] woke

let test_approval_outside_the_group_wakes_no_one () =
  let _, woke =
    step Patchbay_engine.empty_state
      (verdict ~producer:"outsider" ~verification_id:"vrf-1" S.Verdict_approved)
  in
  Alcotest.check woken "woken" [] woke

let test_a_task_the_coordinator_creates_wakes_an_idle_worker () =
  let _, woke =
    step Patchbay_engine.empty_state (created ~created_by:"coordinator" "task-2")
  in
  Alcotest.check woken "woken" [ ("w1", "created-to-workers") ] woke

(* A worker's own Task, or one made outside the patch, is not the
   coordinator's hand-out. *)
let test_a_task_another_keeper_creates_wakes_no_one () =
  List.iter
    (fun created_by ->
      let _, woke =
        step Patchbay_engine.empty_state (created ~created_by "task-2")
      in
      Alcotest.check woken created_by [] woke)
    [ "w1"; "outsider" ]

let test_a_task_with_no_creator_wakes_no_one () =
  let _, woke = step Patchbay_engine.empty_state (created "task-2") in
  Alcotest.check woken "woken" [] woke

let test_with_every_worker_busy_the_task_waits_for_the_group () =
  let busy : Patchbay_engine.group_roster list =
    [
      {
        group_id = slug "workers";
        members =
          [ ("w1", Patchbay_engine.Member_busy); ("w2", Patchbay_engine.Member_busy) ];
      };
    ]
  in
  let _, reached =
    step ~rosters:busy Patchbay_engine.empty_state
      (created ~created_by:"coordinator" "task-2")
  in
  Alcotest.check woken "reached" [ ("group:workers", "created-to-workers") ] reached

(* Every submission gets a new verification id, so the approval of a redone
   task is new to Sample & Hold. This is why the template has no stalled cable
   yet. *)
let test_a_redone_approval_wakes_the_coordinator_again () =
  let state, first =
    step Patchbay_engine.empty_state
      (verdict ~producer:"w1" ~verification_id:"vrf-1" S.Verdict_approved)
  in
  let _, second =
    step state
      (verdict ~producer:"w1" ~verification_id:"vrf-2" S.Verdict_approved)
  in
  Alcotest.check woken "first approval" coordinator first;
  Alcotest.check woken "second approval" coordinator second

(* Query.patchbay offers what this build ships, each template projected as a
   patch under its own id. *)
let test_query_offers_the_shipped_templates () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir (fun base_path ->
      let config = Workspace_utils.default_config base_path in
      ignore (Masc.Workspace.init config ~agent_name:None : string);
      let config_root = Filename.concat base_path "empty-fusion-config" in
      Unix.mkdir config_root 0o700;
      Masc_test_deps.with_process_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
      let response =
        Masc.Graphql_api.handle_query ~config
          ~caller:(Masc_test_deps.operator_caller ())
          ~query:
            "{ patchbay { templates { templateId patch { id cables { id } } } \
             refusedTemplates { idOrFile } } }"
          ()
      in
      let unexpected what =
        Alcotest.failf "expected %s in %s" what response.body
      in
      let field key = function
        | `Assoc fields -> (
            match List.assoc_opt key fields with
            | Some value -> value
            | None -> unexpected key)
        | _ -> unexpected key
      in
      let items = function `List items -> items | _ -> unexpected "a list" in
      let text = function `String s -> s | _ -> unexpected "a string" in
      let patchbay =
        Yojson.Safe.from_string response.body |> field "data" |> field "patchbay"
      in
      let offered =
        patchbay |> field "templates" |> items
        |> List.map (fun row ->
               let patch = field "patch" row in
               ( text (field "templateId" row),
                 text (field "id" patch),
                 patch |> field "cables" |> items
                 |> List.map (fun cable -> text (field "id" cable)) ))
      in
      Alcotest.(check (list (triple string string (list string))))
        "templates"
        (List.map
           (fun (d : Patchbay_toml.patch_doc) ->
             (d.id, d.id, List.map (fun (c : S.cable) -> c.id) d.cables))
           shipped.templates)
        offered;
      Alcotest.(check int)
        "refusedTemplates" 0
        (List.length (patchbay |> field "refusedTemplates" |> items)))

(* Imported preset workflows use the producer's real subject/attribution.
   No event is relabelled to make a Join finish. *)
let preset id =
  match List.find_opt (fun (doc : Patchbay_toml.patch_doc) -> String.equal doc.id id) shipped.templates with
  | Some doc -> {doc with enabled = true}
  | None -> Alcotest.failf "missing shipped preset %s" id

let roster group names : Patchbay_engine.group_roster =
  {group_id = slug group; members = List.map (fun name -> name, Patchbay_engine.Member_idle) names}

let route_preset ?(eval_gate = fun _ -> true) id rosters state producer =
  Patchbay_engine.step_trigger ~patches:[preset id] ~eval_gate
    ~rosters ~owner_of_subject:(fun ~subject_key:_ -> Some "maker")
    state (P.envelope producer)

let wake_names effects = List.filter_map (function
  | Patchbay_engine.Wake_keeper {keeper_name; _} -> Some keeper_name
  | Enqueued_group_inbox _ | Emit_derived_trigger _ | Quorum_understaffed _
  | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_fusion_deliberate _ -> None) effects
let check_wakes label names effects = Alcotest.(check (list string)) label names (wake_names effects)
let task ?(goals = []) ?event_id ~actor task_id move =
  let move_name = match move with
    | P.Created -> "created"
    | P.Submitted -> "submitted"
    | P.Transitioned transition -> S.task_transition_to_string transition in
  let revision = task_id ^ "-" ^ move_name in
  let event_id = Option.value event_id ~default:("event-" ^ revision) in
  P.Task_moved { event_id; task_id; move; goal_ids = goals;
    revision_digest = "revision-" ^ revision; actor = Some actor }
let judged ~task_id ~producer outcome =
  P.Verdict_given {event_id = "verdict-" ^ task_id; task_id;
    verification_id = "verification-" ^ task_id; verdict = outcome;
    goal_ids = []; producer = Some producer; actor = Some "verifier-run"}
let radio_output output_id =
  let event_id = "radio-" ^ output_id in
  P.Addon_output_committed {
    event_id; parents = None; run_id = "radio"; installation_id = "radio"; output_id;
    output_ref = {kind = FC.Addon_output_ref; id = "radio/radio:" ^ output_id;
      revision_digest = event_id} }

let tool tool_name =
  P.Tool_settled {event_id = "tool-" ^ tool_name; tool_name; outcome = P.Succeeded; actor = Some "maker"}

(* The named workflows below check who gets each delivery. This inventory
   also checks intermediate cables. Only producers supply inputs. Repeating
   unchanged work lets the engine itself generate a stall. *)
let dispatch_walks =
  let walk ?gate id groups inputs =
    let run () =
      let patch = preset id in
      if patch.cables = [] then Alcotest.failf "%s has no cable to dispatch" id;
      let eval_gate condition =
        if Some condition = gate then true
        else Alcotest.failf "%s asked about an unexpected gate %s" id
            (Patchbay_toml.gate_to_string condition)
      in
      let step state input =
        Patchbay_engine.step_trigger ~patches:[patch] ~rosters:groups ~eval_gate
          ~owner_of_subject:(fun ~subject_key:_ -> Some "maker")
          state (P.envelope input) |> fst
      in
      let state = List.fold_left step Patchbay_engine.empty_state inputs in
      List.iter (fun (cable : S.cable) ->
          if Option.is_none (Patchbay_engine.cable_last_activity state
              ~patch_id:id ~cable_id:cable.id) then
            Alcotest.failf "%s cable %s from %s never dispatched" id cable.id
              (FC.out_jack_to_string cable.from_jack)) patch.cables
    in
    id, run
  in
  let submit = task ~actor:"maker" "task-1" P.Submitted in
  let resubmit = task ~event_id:"resubmitted" ~actor:"maker" "task-1" P.Submitted in
  let approve = judged ~task_id:"task-1" ~producer:"maker" S.Verdict_approved in
  let reject = judged ~task_id:"rework" ~producer:"maker" S.Verdict_rejected in
  let post = tool "masc_board_post" in
  let idle group = S.Gate_group_has_idle (slug group) in
  [ walk "make-and-review" rosters
      [created ~created_by:"coordinator" "task-1";
       verdict ~producer:"w1" ~verification_id:"review" S.Verdict_approved];
    walk "preset-starter-handoff"
      [roster "builders" ["maker"]; roster "reviewers" ["reviewer"]] [submit; reject];
    walk "preset-solo-workbench" [roster "solo-desk" ["maker"]] [submit; reject];
    walk ~gate:S.Gate_approval_clear "preset-goal-campaign"
      [roster "campaign-squad" ["maker"]; roster "campaign-leads" ["lead"]]
      [task ~goals:["goal-1"] ~actor:"operator" "task-1" P.Created; submit; approve];
    walk ~gate:S.Gate_approval_clear "preset-publishing-house"
      [roster "writers-desk" ["maker"]; roster "copy-edit" ["editor"];
       roster "art-layout" ["layout"]; roster "chief-press" ["chief"]]
      [submit; resubmit; approve; reject];
    walk ~gate:(idle "sre-release") "preset-it-studio"
      [roster "app-builders" ["maker"]; roster "code-review" ["reviewer"];
       roster "sre-release" ["release"]]
      [submit; resubmit; approve; task ~actor:"maker" "task-1" (P.Transitioned S.Task_done);
       reject];
    walk "preset-music-studio"
      [roster "mix-bus" ["maker"]; roster "master-qc" ["qc-a"; "qc-b"];
       roster "studio-leads" ["lead"]]
      [tool "music_add_phrase"; tool "music_edit_audio"; submit; resubmit; reject; approve];
    walk ~gate:S.Gate_approval_clear "preset-tool-safety-audit"
      [roster "security-auditors" ["maker"]; roster "release-desk" ["release"]]
      [post; approve];
    walk "preset-watch-radar"
      [roster "radar-patrol" ["patrol"]; roster "duty-leads" ["lead"]]
      [post; post; P.Group_all_idle {event_id = "idle"; group_id = slug "radar-patrol"}];
    walk ~gate:(idle "incident-group") "preset-tool-tapout-rescue"
      [roster "incident-group" ["responder"]; roster "ops-chronicle" ["scribe"]]
      [P.Tool_settled {event_id = "failed"; tool_name = "masc_lane_act";
         outcome = P.Failed; actor = Some "maker"}; tool "masc_transition"];
    walk "preset-addon-bidirectional" [roster "triage-analysts" ["maker"]]
      [P.Addon_output_committed {event_id = "probe"; parents = None; run_id = "telemetry";
         installation_id = "metrics-probe"; output_id = "anomaly_detected";
         output_ref = {kind = FC.Addon_output_ref; id = "telemetry/metrics-probe:anomaly_detected";
           revision_digest = "sample"}}; approve; reject];
    walk "preset-broadcast-station"
      [roster "broadcast-producers" ["maker"]; roster "broadcast-directors" ["director"];
       roster "broadcast-hosts" ["host"]; roster "broadcast-panel" ["panelist"];
       roster "broadcast-editors" ["editor"]]
      [P.Addon_output_committed {event_id = "ext-req"; parents = None; run_id = "radio";
         installation_id = "radio"; output_id = "external_requests";
         output_ref = {kind = FC.Addon_output_ref; id = "radio/radio:external_requests";
           revision_digest = "ext-1"}};
       P.Addon_output_committed {event_id = "human-req"; parents = None; run_id = "radio";
         installation_id = "radio"; output_id = "human_requests";
         output_ref = {kind = FC.Addon_output_ref; id = "radio/radio:human_requests";
           revision_digest = "hum-1"}};
       tool "radio_generate"; tool "radio_cue";
       radio_output "script_review"; radio_output "panel_ask";
       submit; resubmit; reject; approve] ]

let test_every_template_has_a_walk () =
  Alcotest.(check (list string)) "one dispatch walk per shipped template"
    (List.map (fun (d : Patchbay_toml.patch_doc) -> d.id) shipped.templates |> List.sort String.compare)
    (List.map fst dispatch_walks |> List.sort String.compare)

let test_starter_returns_the_producers_verdict () =
  let groups = [roster "builders" ["maker"]; roster "reviewers" ["reviewer"]] in
  let state, fx = route_preset "preset-starter-handoff" groups Patchbay_engine.empty_state
      (task ~actor:"maker" "task-1" P.Submitted) in
  check_wakes "submission reaches review" ["reviewer"] fx;
  let _, fx = route_preset "preset-starter-handoff" groups state
      (judged ~task_id:"task-1" ~producer:"maker" S.Verdict_rejected) in
  check_wakes "the submitted work's rejection returns to its maker" ["maker"] fx

let test_repeat_escalates_at_the_blocked_reviewer () =
  let check id groups expected =
    let step state event_id =
      route_preset id groups state
        (task ~event_id ~actor:"maker" "work" P.Submitted) in
    let state, initial = step Patchbay_engine.empty_state "original" in
    check_wakes "original reviewers" expected initial;
    let state, repeated = step state "resubmitted" in
    check_wakes "only one lead hears the first blocked handoff" ["lead"] repeated;
    let _, unchanged = step state "still-unchanged" in
    check_wakes "no further escalation until the work changes" [] unchanged
  in
  check "preset-publishing-house"
    [roster "writers-desk" ["maker"]; roster "copy-edit" ["editor"];
     roster "art-layout" ["layout"]; roster "chief-press" ["lead"]]
    ["editor"; "layout"];
  check "preset-it-studio"
    [roster "app-builders" ["maker"]; roster "code-review" ["reviewer"];
     roster "sre-release" ["lead"]] ["reviewer"];
  check "preset-music-studio"
    [roster "mix-bus" ["maker"]; roster "master-qc" ["a"; "b"];
     roster "studio-leads" ["lead"]] ["a"; "b"];
  check "preset-broadcast-station"
    [roster "broadcast-producers" ["maker"]; roster "broadcast-directors" ["director"];
     roster "broadcast-hosts" ["lead"]; roster "broadcast-panel" ["panelist"];
     roster "broadcast-editors" ["editor"]] ["director"]

let test_campaign_joins_only_the_same_task () =
  let groups = [roster "campaign-squad" ["maker"]; roster "campaign-leads" ["lead"]] in
  let step = route_preset "preset-goal-campaign" groups in
  let state, fx = step Patchbay_engine.empty_state
      (task ~goals:["goal-1"] ~actor:"operator" "task-1" P.Created) in
  check_wakes "a Goal-linked task starts the squad" ["maker"] fx;
  let state, fx = step state (task ~actor:"maker" "task-1" P.Submitted) in
  check_wakes "submission alone does not report completion" [] fx;
  let state, fx = step state (judged ~task_id:"task-other" ~producer:"maker" S.Verdict_approved) in
  check_wakes "a different task cannot release the Join" [] fx;
  let _, fx = step state (judged ~task_id:"task-1" ~producer:"maker" S.Verdict_approved) in
  check_wakes "same task submission and approval reach the lead" ["lead"] fx

let test_publication_joins_manuscript_submission_and_approval () =
  let groups = [roster "writers-desk" ["maker"]; roster "copy-edit" ["editor"];
    roster "art-layout" ["layout"]; roster "chief-press" ["chief"]] in
  let step = route_preset "preset-publishing-house" groups in
  let state, fx = step Patchbay_engine.empty_state (task ~actor:"maker" "manuscript" P.Submitted) in
  check_wakes "submission notifies editing and layout" ["editor"; "layout"] fx;
  let state, fx = step state (judged ~task_id:"layout-task" ~producer:"layout" S.Verdict_approved) in
  check_wakes "layout's separate task is not manuscript approval" [] fx;
  let _, fx = step state (judged ~task_id:"manuscript" ~producer:"maker" S.Verdict_approved) in
  check_wakes "the same manuscript reaches the chief" ["chief"] fx

let test_it_release_joins_task_completion_not_a_tool_name () =
  let groups = [roster "app-builders" ["maker"]; roster "code-review" ["reviewer"];
    roster "sre-release" ["release"]] in
  let step = route_preset "preset-it-studio" groups in
  let state, fx = step Patchbay_engine.empty_state (task ~actor:"maker" "task-1" P.Submitted) in
  check_wakes "submitted work reaches review" ["reviewer"] fx;
  let state, fx = step state (judged ~task_id:"task-1" ~producer:"maker" S.Verdict_approved) in
  check_wakes "approval waits for completion" [] fx;
  let state, fx = step state (tool "masc_transition") in
  check_wakes "a tool-name subject does not stand in for task completion" [] fx;
  let state, fx = step state (task ~actor:"maker" "other-task" (P.Transitioned S.Task_done)) in
  check_wakes "other task completion cannot release" [] fx;
  let _, fx = step state (task ~actor:"maker" "task-1" (P.Transitioned S.Task_done)) in
  check_wakes "the same task reaches release" ["release"] fx

let test_board_post_success_notifies_audit_and_radar () =
  let groups = [roster "security-auditors" ["auditor"]; roster "release-desk" ["release"];
    roster "radar-patrol" ["patrol"]] in
  let post = tool "masc_board_post" in
  let state, fx = route_preset "preset-tool-safety-audit" groups Patchbay_engine.empty_state post in
  check_wakes "successful post reaches the auditor at tick" ["auditor"] fx;
  let _, fx = route_preset "preset-tool-safety-audit" groups state
      (judged ~task_id:"audit-task" ~producer:"auditor" S.Verdict_approved) in
  check_wakes "approval of the auditor's own Task reaches release" ["release"] fx;
  let _, fx = route_preset "preset-watch-radar" groups Patchbay_engine.empty_state post in
  check_wakes "successful tool post reaches patrol" ["patrol"] fx;
  let failed = P.Tool_settled {event_id = "failed-post"; tool_name = "masc_board_post";
    outcome = P.Failed; actor = Some "maker"} in
  List.iter (fun id ->
    let _, fx = route_preset id groups Patchbay_engine.empty_state failed in
    check_wakes "failed post is not a completed publication" [] fx)
    ["preset-tool-safety-audit"; "preset-watch-radar"]

let test_music_independent_tools_and_mix_task_verdict () =
  let groups = [roster "mix-bus" ["maker"]; roster "master-qc" ["qc-a"; "qc-b"]] in
  let step = route_preset "preset-music-studio" groups in
  let state, fx = step Patchbay_engine.empty_state (tool "music_add_phrase") in
  check_wakes "phrase success independently notifies mix" ["maker"] fx;
  let state, fx = step state (tool "music_edit_audio") in
  check_wakes "edit success independently notifies mix" ["maker"] fx;
  let state, fx = step state (task ~actor:"maker" "mix-task" P.Submitted) in
  check_wakes "submitted mix reaches both mastering reviewers" ["qc-a"; "qc-b"] fx;
  let _, fx = step state (judged ~task_id:"mix-task" ~producer:"maker" S.Verdict_rejected) in
  check_wakes "mix rejection returns to its producer" ["maker"] fx;
  let _, fx = step state (judged ~task_id:"mix-task" ~producer:"maker" S.Verdict_approved) in
  Alcotest.(check bool) "approved mix refreshes the bounce add-on" true
    (List.exists (function
      | Patchbay_engine.Trigger_addon_refresh {run_id; installation_id; _} ->
        String.equal run_id "studio" && String.equal installation_id "master-deck"
      | Wake_keeper _ | Enqueued_group_inbox _ | Emit_derived_trigger _ | Quorum_understaffed _
      | Trigger_addon_act _ | Trigger_fusion_deliberate _ -> false) fx)

let check_only_wake label keeper mode = function
  | [Patchbay_engine.Wake_keeper {keeper_name; wake; _}] ->
      Alcotest.(check (pair string string)) label
        (keeper, FC.wake_mode_to_string mode) (keeper_name, FC.wake_mode_to_string wake)
  | _ -> Alcotest.failf "%s: expected exactly one Keeper wake" label

let test_addon_triage_verdict_switch () =
  let triage = roster "triage-analysts" ["maker"] in
  let anomaly = P.Addon_output_committed {
    event_id = "anomaly-1"; parents = None; run_id = "telemetry";
    installation_id = "metrics-probe"; output_id = "anomaly_detected";
    output_ref = {kind = FC.Addon_output_ref; id = "telemetry/metrics-probe:anomaly_detected";
      revision_digest = "sample-1"} } in
  let state, fx = route_preset "preset-addon-bidirectional" [triage]
      Patchbay_engine.empty_state anomaly in
  check_only_wake "an anomaly starts triage" "maker" FC.Wake_now fx;
  (* A recheck belongs to the busy owner even when another analyst is idle. *)
  let step = route_preset "preset-addon-bidirectional"
      [{triage with members = ["maker", Patchbay_engine.Member_busy; "other", Member_idle]}] in
  let state, fx = step state (task ~actor:"maker" "triage-task" P.Submitted) in
  Alcotest.(check int) "submission alone takes neither branch" 0 (List.length fx);
  List.iter (fun outcome ->
    let _, effects = step state (judged ~task_id:"unrelated" ~producer:"outsider" outcome) in
    Alcotest.(check int) "another group's verdict cannot refresh or wake triage" 0
      (List.length effects)) [S.Verdict_approved; S.Verdict_rejected];
  let decide outcome = step state (judged ~task_id:"triage-task" ~producer:"maker" outcome) in
  let _, fx = decide S.Verdict_rejected in
  check_only_wake "a rejection returns to the triage owner" "maker" FC.Wake_now fx;
  match snd (decide S.Verdict_approved) with
  | [Patchbay_engine.Trigger_addon_refresh {run_id; installation_id; _}] ->
      Alcotest.(check (pair string string)) "approval refreshes the originating probe"
        ("telemetry", "metrics-probe") (run_id, installation_id)
  | _ -> Alcotest.fail "approval must only refresh the probe"

let test_tool_failure_rescue_gate () =
  let step status event =
    let incident : Patchbay_engine.group_roster =
      {group_id = slug "incident-group"; members = ["responder", status]} in
    let eval_gate = function
      | S.Gate_group_has_idle group ->
          FC.equal_slug group incident.group_id && status = Patchbay_engine.Member_idle
      | _ -> Alcotest.fail "expected the incident group's idle gate" in
    route_preset ~eval_gate "preset-tool-tapout-rescue"
      [incident; roster "ops-chronicle" ["scribe"]] Patchbay_engine.empty_state event |> snd in
  let failed = P.Tool_settled {event_id = "failed-act"; tool_name = "masc_lane_act";
    outcome = P.Failed; actor = Some "maker"} in
  Alcotest.(check int) "a closed gate neither wakes nor queues a rescue" 0
    (List.length (step Member_busy failed));
  check_only_wake "an idle responder gets an immediate rescue" "responder" FC.Wake_now
    (step Member_idle failed);
  Alcotest.(check int) "a successful action needs no rescue" 0
    (List.length (step Member_idle (tool "masc_lane_act")));
  check_only_wake "a successful transition is carried to the chronicle" "scribe" FC.Wake_carry
    (step Member_busy (tool "masc_transition"))

let test_broadcast_station_routes_requests_media_speech_and_qc () =
  let groups = [
    roster "broadcast-producers" ["maker"];
    roster "broadcast-directors" ["director"];
    roster "broadcast-hosts" ["host"];
    roster "broadcast-panel" ["panelist"];
    roster "broadcast-editors" ["editor"];
  ] in
  let step = route_preset "preset-broadcast-station" groups in
  let ext_req = P.Addon_output_committed {
    event_id = "radio-ext-1"; parents = None; run_id = "radio";
    installation_id = "radio"; output_id = "external_requests";
    output_ref = {kind = FC.Addon_output_ref; id = "radio/radio:external_requests";
      revision_digest = "ext-1"} } in
  let human_req = P.Addon_output_committed {
    event_id = "radio-human-1"; parents = None; run_id = "radio";
    installation_id = "radio"; output_id = "human_requests";
    output_ref = {kind = FC.Addon_output_ref; id = "radio/radio:human_requests";
      revision_digest = "hum-1"} } in
  let state, fx = step Patchbay_engine.empty_state ext_req in
  check_wakes "external agent request wakes a producer" ["maker"] fx;
  let state, fx = step state human_req in
  check_wakes "human request wakes a director" ["director"] fx;
  let state, fx = step state (tool "radio_generate") in
  check_wakes "generated media wakes a host" ["host"] fx;
  let state, fx = step state (tool "radio_cue") in
  check_wakes "stage cue wakes a host" ["host"] fx;
  let state, fx = step state (tool "radio_speak") in
  check_wakes "a tool result alone does not open the panel" [] fx;
  let state, fx = step state (radio_output "script_review") in
  check_wakes "submitted copy goes to the editor" ["editor"] fx;
  let state, fx = step state (radio_output "panel_ask") in
  check_wakes "a real invitation wakes a panelist" ["panelist"] fx;
  let state, fx = step state (task ~actor:"maker" "show-task" P.Submitted) in
  check_wakes "producer submission reaches director review" ["director"] fx;
  let _, fx = step state (judged ~task_id:"show-task" ~producer:"maker" S.Verdict_rejected) in
  check_wakes "rejection returns to the producer" ["maker"] fx;
  let _, fx = step state (judged ~task_id:"show-task" ~producer:"maker" S.Verdict_approved) in
  Alcotest.(check bool) "approval refreshes the radio add-on" true
    (List.exists (function
      | Patchbay_engine.Trigger_addon_refresh {run_id; installation_id; _} ->
        String.equal run_id "radio" && String.equal installation_id "radio"
      | Wake_keeper _ | Enqueued_group_inbox _ | Emit_derived_trigger _ | Quorum_understaffed _
      | Trigger_addon_act _ | Trigger_fusion_deliberate _ -> false) fx)

let () =
  Alcotest.run "Patchbay_templates"
    [
      ( "shipped",
        [
          Alcotest.test_case "every template reads" `Quick
            test_every_template_reads;
          Alcotest.test_case "every template saves as a patch" `Quick
            test_every_template_saves_as_a_patch;
          Alcotest.test_case "every template has a dispatch walk"
            `Quick test_every_template_has_a_walk;
          Alcotest.test_case "every template ships turned off" `Quick
            test_every_template_ships_turned_off;
          Alcotest.test_case "templates are read in place" `Quick
            test_templates_are_read_in_place;
        ] );
      ( "every cable dispatches",
        List.map (fun (id, run) -> Alcotest.test_case id `Quick run) dispatch_walks );
      ( "preset event paths", [
          Alcotest.test_case "repeated work escalates from the blocked reviewer" `Quick
            test_repeat_escalates_at_the_blocked_reviewer;
          Alcotest.test_case "starter returns producer verdict" `Quick test_starter_returns_the_producers_verdict;
          Alcotest.test_case "campaign joins the same task" `Quick test_campaign_joins_only_the_same_task;
          Alcotest.test_case "publication joins manuscript submission and approval" `Quick test_publication_joins_manuscript_submission_and_approval;
          Alcotest.test_case "IT release joins task completion" `Quick test_it_release_joins_task_completion_not_a_tool_name;
          Alcotest.test_case "successful Board-post tool paths" `Quick test_board_post_success_notifies_audit_and_radar;
          Alcotest.test_case "music tools and mix task verdict" `Quick test_music_independent_tools_and_mix_task_verdict;
          Alcotest.test_case "add-on triage verdict switch" `Quick test_addon_triage_verdict_switch;
          Alcotest.test_case "tool failure rescue gate" `Quick test_tool_failure_rescue_gate;
          Alcotest.test_case "broadcast station requests, media, speech, and QC" `Quick
            test_broadcast_station_routes_requests_media_speech_and_qc;
        ] );
      ( "scan",
        [
          Alcotest.test_case "Fusion template names round-trip without slug collisions" `Quick test_fusion_profiles_preserve_configured_names;
          Alcotest.test_case "effective Fusion template policy and collisions" `Quick test_fusion_template_refusals;
          Alcotest.test_case "reports what it cannot offer" `Quick
            test_scan_reports_what_it_cannot_offer;
          Alcotest.test_case "sorts templates by id" `Quick
            test_scan_sorts_templates_by_id;
        ] );
      ( "make-and-review",
        [
          Alcotest.test_case "a Task the coordinator creates wakes an idle worker"
            `Quick test_a_task_the_coordinator_creates_wakes_an_idle_worker;
          Alcotest.test_case "a Task another Keeper creates wakes no one" `Quick
            test_a_task_another_keeper_creates_wakes_no_one;
          Alcotest.test_case "a Task with no creator wakes no one" `Quick
            test_a_task_with_no_creator_wakes_no_one;
          Alcotest.test_case "with every worker busy the Task waits for the group"
            `Quick test_with_every_worker_busy_the_task_waits_for_the_group;
          Alcotest.test_case "an approval wakes the coordinator" `Quick
            test_approval_wakes_the_coordinator;
          Alcotest.test_case "a rejection wakes no one through the patch"
            `Quick test_rejection_wakes_no_one_through_the_patch;
          Alcotest.test_case "an approval outside the group wakes no one"
            `Quick test_approval_outside_the_group_wakes_no_one;
          Alcotest.test_case "a redone approval wakes the coordinator again"
            `Quick test_a_redone_approval_wakes_the_coordinator_again;
        ] );
      ( "query",
        [
          Alcotest.test_case "Query.patchbay offers the shipped templates"
            `Quick test_query_offers_the_shipped_templates;
        ] );
    ]
