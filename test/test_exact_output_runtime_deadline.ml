open Alcotest
open Masc

module EO = Agent_core.Exact_output
module Registry = Runtime_exact_output_registry

let require_ok label = function Ok value -> value | Error _ -> fail label
let lane_id = "librarian_exact"
let messages = [ Llm_provider.Types.user_msg "Return one JSON object." ]
let requirement =
  EO.make_output_requirement
    ~schema:(`Assoc [ "type", `String "object" ])
    ~minimum_guarantee:EO.Json_syntax

(* The models the cases call, each by an order of its own. *)
type model =
  | Luna
  | Terra
  | No_catalog_row
      (** The file describes it, so a slot naming it loads (RFC
          exact-lane-walks-one-slot-list Q4), and the AGENT_CORE catalog has no
          row for it, so the registry leaves that slot out. *)

let api_name = function
  | Luna -> "gpt-5.6-luna"
  | Terra -> "gpt-5.6-terra"
  | No_catalog_row -> "no-catalog-row"

let order_name = function
  | Luna -> "luna"
  | Terra -> "terra"
  | No_catalog_row -> "no-catalog-row"

(* The runtime of a step, and the step. *)
let slot ?(account = "openai-responses") model = account ^ "." ^ api_name model

let step ?(account = "openai-responses") model =
  Printf.sprintf
    "{ service = \"openai-responses\", model = %S, accounts = [%S] }"
    (api_name model)
    account

(* What a lane names: steps, or runtime ids. *)
let steps calls = Printf.sprintf "steps = [%s]" (String.concat ", " calls)

let slots ids =
  Printf.sprintf "slots = [%s]" (String.concat ", " (List.map (Printf.sprintf "%S") ids))

let lane_table lane models =
  Printf.sprintf "[runtime.exact_output_lanes.%s]\n%s\nmax_output_tokens = 4096\n" lane models

let order name calls = Printf.sprintf "[runtime.orders.%s]\n%s\n" name (steps calls)

let description = function
  | Luna | Terra -> ""
  | No_catalog_row ->
    "[runtime.services.openai-responses.models.no-catalog-row]\n\
     max-context = 8192\n\
     tools-support = false\n"

(* A second account of the service, called behind the first: a walk goes past
   an account that is off. *)
let second_account ~enabled model =
  Printf.sprintf
    {|[providers.second]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
catalog-provider = "openai-responses"
enabled = %b
%s = 91.5
[providers.second.credentials]
type = "env"
key = "OPENAI_API_KEY"
|}
    enabled
    Runtime_schema.exact_body_timeout_s_key
  ^ order "second" [ step Luna; step ~account:"second" model ]
  ^ description model

(* An account of the service that declares no whole-request deadline, and the
   slot and the step it is called by. *)
let account_without_deadline =
  {|[providers.nodeadline]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
catalog-provider = "openai-responses"
[providers.nodeadline.credentials]
type = "env"
key = "OPENAI_API_KEY"
|}

let gap_slot = slot ~account:"nodeadline" Luna
let gap_step = step ~account:"nodeadline" Luna

(* Every exact lane names [lanes_call], unless [librarian] says otherwise for
   the Librarian's. *)
let runtime_toml ?(models = [ Luna ]) ?(default = Luna) ?(lanes_call = steps [ step Luna ])
    ?(librarian = lanes_call) ?(extra = "") ~connect ~body () =
  let deadline key = function
    | None -> ""
    | Some value -> Printf.sprintf "%s = %.1f\n" key value
  in
  Printf.sprintf {|[runtime]
default = %S
%s
[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
%s%s
[providers.openai-responses.credentials]
type = "env"
key = "OPENAI_API_KEY"
%s%s|}
    (order_name default)
    (String.concat "\n"
       (List.map
          (fun lane ->
             lane_table lane (if String.equal lane lane_id then librarian else lanes_call))
          (List.sort_uniq String.compare
             (lane_id :: Standalone_lane.required_ids))))
    (deadline Runtime_schema.connect_timeout_s_key connect)
    (deadline Runtime_schema.exact_body_timeout_s_key body)
    (String.concat ""
       (List.map
          (fun model -> order (order_name model) [ step model ] ^ description model)
          models))
    extra

let ready target =
  (match EO.project_request_body ~target ~messages requirement with
   | Ok _ -> ()
   | Error error -> failf "Exact projection: %s" (EO.admission_error_reason error));
  let selected = EO.resolve_target target |> require_ok "resolve frozen credential" in
  match EO.admit ~target:selected ~messages requirement with
  | Ok plan -> plan
  | Error error -> failf "Exact admission: %s" (EO.admission_error_reason error)

let declared_target ~connect ~body : EO.declared_target =
    { target_ref = slot Luna
    ; binding =
        Llm_provider.Provider_config.make
          ~kind:Llm_provider.Provider_config.OpenAI_compat
          ~provider_id:"openai-responses"
          ~model_id:(api_name Luna)
          ~base_url:"https://api.openai.com"
          ~request_path:"/v1/responses"
          ?connect_timeout_s:connect
          ()
    ; credential =
        EO.Credential_resolved (Llm_provider.Secret.of_string "synthetic-no-network")
    ; body_timeout_s = body
    ; model_declaration = EO.No_model_declaration }

let admitted_declared_target (target : EO.declared_target) =
  let snapshot =
    EO.load_resolver_snapshot
      ~target_binding_policy:EO.Exclude_unbound_targets
      ~catalog:(EO.Embedded_with_targets [ target ]) ()
    |> require_ok "expected declared target snapshot"
  in
  EO.admit_target_ref snapshot target.target_ref
  |> require_ok "expected admitted target"

let expected_plan ~connect ~body =
  admitted_declared_target (declared_target ~connect ~body)
  (* The runtime bootstrap runs this target through a lane that declares
     [max_output_tokens = 4096]; the expected plan must carry the same budget
     or the fingerprints differ for a reason this test is not about. *)
  |> fun admitted -> EO.admitted_target_with_max_tokens admitted 4096
  |> ready

let published_target () =
  let registry = Registry.current () |> require_ok "published registry" in
  match Registry.resolve_lane registry ~lane_id with
  | Ok { slots = [ Registry.Http slot ] } -> slot.admitted_target
  | _ -> fail "expected one admitted Librarian slot"

let with_runtime_fixture f =
  Adopted_workspace.with_adopted None @@ fun () ->
  Masc_test_deps.with_process_env "OPENAI_API_KEY" (Some "synthetic-no-network") @@ fun () ->
  let root = Filename.temp_dir "exact-runtime-deadline-" "" in
  Masc_test_deps.with_workspace root @@ fun () ->
  let config_root = Config_dir_resolver.base_path_config_root ~cwd:root root in
  let previous_runtime = Runtime.For_testing.snapshot () in
  let previous_startup = Runtime_startup_state.get () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    (* The production withdrawal: it also clears a stale registry a case
       left behind when it failed between a kept save and the fixing one. *)
    Runtime.unpublish_exact_output_registry () |> require_ok "unpublish fixture registry";
    Runtime.For_testing.restore previous_runtime;
    Runtime_startup_state.set previous_startup;
    (Llm_provider.Catalog_snapshot.publish previous_catalog);
    Fs_compat.remove_tree root) @@ fun () ->
  (Llm_provider.Catalog_snapshot.reset ());
  Fs_compat.mkdir_p config_root;
  let path = Filename.concat config_root "runtime.toml" in
  (* What a server does at boot: load the runtimes, then publish the
     exact-output registry from them. A save publishes the first one after a
     boot that could not. *)
  Runtime.install_first_registry Server_runtime_bootstrap.first_registry;
  let boot text =
    Fs_compat.save_file path text;
    (match Runtime.init_default ~config_path:path with
     | Ok () -> ()
     | Error detail -> failf "runtime initialization: %s" detail);
    Server_runtime_bootstrap.publish_exact_output_registry ()
  in
  (* What POST /api/v1/runtime/config/raw does once the text validates. *)
  let save text = Runtime.save_config_text ~runtime_config_path:path text in
  f ~path ~boot ~save

let with_runtime f =
  with_runtime_fixture @@ fun ~path:_ ~boot ~save:_ ->
  let load ~connect ~body =
    boot (runtime_toml ~connect ~body ());
    let runtime = match Runtime.get_runtimes () with
      | [ runtime ] -> runtime | _ -> fail "expected one runtime" in
    check (option (float 0.0)) "declared Exact body deadline" body
      runtime.provider.exact_body_timeout_s;
    (match runtime.Runtime_instance.execution with
     | Runtime_execution.Agent_core sealed ->
       check (option (float 0.0)) "ordinary connection deadline is unchanged" connect
         (Runtime_account_access.api_declaration sealed).connect_timeout_s
     | _ -> fail "expected the API runtime");
    let inventory = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let open Yojson.Safe.Util in
    let entry = match inventory |> member "providers" |> to_list with
      | [ entry ] -> entry | _ -> fail "expected one dashboard runtime" in
    let declared = entry |> member "declared_spec" |> member "provider" in
    check bool "dashboard exposes the declared Exact deadline" true
      ((declared |> member "exact_body_timeout_s") = Json_util.float_opt_to_json body);
    published_target ()
  in
  f load

let test_body_only_declaration_reaches_exact () =
  with_runtime @@ fun load ->
  let connect, body = None, Some 91.5 in
  let actual = load ~connect ~body |> ready in
  check (option (float 0.0)) "body-only plan has no connection deadline" None
    (EO.connect_timeout_s actual);
  check (option (float 0.0)) "body-only plan preserves its total deadline" body
    (EO.body_timeout_s actual);
  check string "bootstrap and direct declared body produce the same plan"
    (EO.plan_fingerprint (expected_plan ~connect ~body)) (EO.plan_fingerprint actual)

let test_deadlines_are_independent_and_frozen () =
  with_runtime @@ fun load ->
  let connect = Some 17.5 in
  let capture body =
    let target = load ~connect ~body in
    let plan = ready target in
    check string "the full frozen plan preserves both declared deadline values"
      (EO.plan_fingerprint (expected_plan ~connect ~body)) (EO.plan_fingerprint plan);
    target, plan
  in
  let first_target, first = capture (Some 91.5) in
  let _, second = capture (Some 55.5) in
  check (option (float 0.0)) "explicit body deadline leaves connection independent" connect
    (EO.connect_timeout_s first);
  check (option (float 0.0)) "explicit body deadline reaches the frozen plan" (Some 91.5)
    (EO.body_timeout_s first);
  check bool "changing only body changes the frozen plan" true
    (EO.plan_fingerprint first <> EO.plan_fingerprint second);
  check string "republishing leaves the captured first target unchanged"
    (EO.plan_fingerprint first) (EO.plan_fingerprint (ready first_target))

let contains ~needle haystack =
  let n = String.length needle
  and h = String.length haystack in
  let rec scan index =
    if index + n > h then false else String.sub haystack index n = needle || scan (index + 1)
  in
  n = 0 || scan 0

let expected_lane_ids =
  List.sort_uniq String.compare
    (lane_id :: Standalone_lane.required_ids)

(* The jobs of [runtime_toml] that are on: those it has a table for, and the
   others, which follow the default order. *)
let lane_ids_that_are_on =
  Standalone_lane.all
  |> List.filter (fun lane -> not (Standalone_lane.states_output_limit lane))
  |> List.map Standalone_lane.to_id
  |> List.sort String.compare

let lane_unavailable registry lane =
  match Registry.resolve_lane registry ~lane_id:lane with
  | Error (Registry.No_admitted_lane_slots _) -> true
  | Error (Registry.Exact_lane_off _) | Error (Registry.Exact_lane_unconfigured _) | Ok _ -> false

(* A connect deadline ends at the response headers, so a provider that
   declares only [connect-timeout-s] would read the Exact body with no
   deadline (#36979). Boot loads the file anyway and records the slot as left
   out of every lane, naming it and its provider (#38779). Every lane here
   names only that slot and no CLI slot, so each is emptied: each is
   unavailable on its own, and the registry still publishes because an
   emptied mandatory lane is not required at publication. *)
(* RFC operator-quiz §4.3 K1: an add-on lane takes the built-in lanes' body
   deadline rule unchanged, and the boot record names the add-on table, not a
   [runtime.exact_output_lanes] one. *)
let test_an_addon_lane_slot_without_a_body_deadline_is_named () =
  with_runtime_fixture @@ fun ~path ~boot:_ ~save:_ ->
  let addon =
    Printf.sprintf
      "\n[runtime.addon_exact_lanes.operator-quiz.author]\n%s\nmax_output_tokens = 4096\n"
      (steps [ step Luna ])
  in
  Fs_compat.save_file path (runtime_toml ~connect:(Some 17.5) ~body:None () ^ addon);
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error detail -> failf "boot must not refuse a connect-only provider: %s" detail);
  let owner = Runtime_schema.Addon (Result.get_ok (Runtime_schema.addon_lane ~declaration_id:"operator-quiz" ~output:"author")) in
  let degradation = Runtime.exact_slot_degradation () in
  match
    List.filter
      (fun (gap : Runtime_config_error.exact_slot_body_deadline_gap) ->
         Runtime_schema.equal_exact_lane_owner gap.owner owner)
      degradation.gaps
  with
  | [ gap ] ->
    check bool "the record names the add-on lane's own table" true
      (contains ~needle:"[runtime.addon_exact_lanes.operator-quiz.author]"
         (Runtime_config_error.exact_slot_body_deadline_gap_to_string gap));
    check bool "the add-on lane is emptied like a built-in lane" true
      (List.mem "operator-quiz/author" degradation.emptied_lane_ids)
  | gaps -> failf "expected one gap for the add-on lane, found %d" (List.length gaps)

let test_connect_only_declaration_is_left_out_at_boot () =
  with_runtime_fixture @@ fun ~path ~boot:_ ~save:_ ->
  Fs_compat.save_file path (runtime_toml ~connect:(Some 17.5) ~body:None ());
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error detail -> failf "boot must not refuse a connect-only provider: %s" detail);
  let degradation = Runtime.exact_slot_degradation () in
  check (list string) "one gap per lane"
    expected_lane_ids
    (List.sort String.compare
       (List.map (fun (gap : Runtime_config_error.exact_slot_body_deadline_gap) -> (Runtime_schema.exact_lane_key gap.owner))
          degradation.gaps));
  List.iter
    (fun (gap : Runtime_config_error.exact_slot_body_deadline_gap) ->
       check string "the record names the slot" (slot Luna) gap.slot_id;
       check string "the record names the provider" "openai-responses" gap.provider_id)
    degradation.gaps;
  check (list string) "every lane is emptied" lane_ids_that_are_on
    (List.sort String.compare degradation.emptied_lane_ids);
  Server_runtime_bootstrap.publish_exact_output_registry ();
  let registry = Registry.current () |> require_ok "the registry still publishes" in
  List.iter
    (fun lane ->
       check bool (lane ^ " is unavailable on its own") true (lane_unavailable registry lane))
    expected_lane_ids

(* One mandatory lane is all gaps with no CLI slot, the other mandatory lane
   has a keyed slot, and the Librarian lane has one of each. The registry
   publishes; the keyed lane works; the emptied lane alone is unavailable and
   reported; the mixed lane admits the keyed slot and drops the gap slot. *)
let turned_off_slot = slot ~account:"second" Luna
let turned_off_step = step ~account:"second" Luna

let mixed_runtime_toml
    ?(emptied_steps = [ gap_step ])
    ?(mixed_steps = [ gap_step; step Luna ])
    ~emptied ~keyed () =
  Printf.sprintf {|[runtime]
default = "luna"

%s
%s
%s
[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
%s = 91.5
[providers.openai-responses.credentials]
type = "env"
key = "OPENAI_API_KEY"

|}
    (lane_table emptied (steps emptied_steps))
    (lane_table keyed (steps [ step Luna ]))
    (lane_table lane_id (steps mixed_steps))
    Runtime_schema.exact_body_timeout_s_key
  ^ account_without_deadline
  ^ order (order_name Luna) [ step Luna ]
  ^ second_account ~enabled:false Luna

let test_a_lane_emptied_by_gaps_is_unavailable_alone () =
  with_runtime_fixture @@ fun ~path ~boot:_ ~save:_ ->
  let emptied, keyed =
    match Standalone_lane.required_ids with
    | [ emptied; keyed ] -> emptied, keyed
    | _ -> fail "this case is written for two mandatory lanes"
  in
  Fs_compat.save_file path (mixed_runtime_toml ~emptied ~keyed ());
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error detail -> failf "boot must not refuse the file: %s" detail);
  let degradation = Runtime.exact_slot_degradation () in
  check (list string) "the emptied lane is reported"
    [ emptied ] degradation.emptied_lane_ids;
  check (list string) "both gap slots are recorded"
    (List.sort String.compare [ emptied; lane_id ])
    (List.sort String.compare
       (List.map (fun (gap : Runtime_config_error.exact_slot_body_deadline_gap) -> (Runtime_schema.exact_lane_key gap.owner))
          degradation.gaps));
  Server_runtime_bootstrap.publish_exact_output_registry ();
  let registry = Registry.current () |> require_ok "the other lanes publish" in
  check bool "the emptied mandatory lane is unavailable" true
    (lane_unavailable registry emptied);
  let selected lane =
    match Registry.resolve_lane registry ~lane_id:lane with
    | Ok resolved -> List.map Registry.lane_slot_id resolved.slots
    | Error _ -> failf "lane %s must resolve" lane
  in
  check (list string) "the keyed mandatory lane works" [ slot Luna ]
    (selected keyed);
  check (list string) "the mixed lane admits the keyed slot" [ slot Luna ]
    (selected lane_id);
  check (list string) "and drops the gap slot" [ gap_slot ]
    (List.filter_map
       (fun (slot : Registry.rejected_slot) ->
          if String.equal slot.lane_id lane_id then Some slot.slot_id else None)
       (Registry.rejected_slots registry))

(* Q5: turning an account off must not stop the file from loading, so a
   mandatory lane whose every slot is a gap or turned off is left empty and
   excused as a lane the gaps empty is: boot publishes, the lane alone is
   unavailable and reported, the other mandatory lane works. *)
let two_mandatory_lanes () =
  match Standalone_lane.required_ids with
  | [ emptied; keyed ] -> emptied, keyed
  | _ -> fail "this case is written for two mandatory lanes"

let publishes_without ~emptied ~keyed =
  check (list string) "the lane left empty is reported"
    [ emptied ] (Runtime.exact_slot_degradation ()).emptied_lane_ids;
  Server_runtime_bootstrap.publish_exact_output_registry ();
  let registry = Registry.current () |> require_ok "the other lanes publish" in
  check bool "the mandatory lane left empty is unavailable" true
    (lane_unavailable registry emptied);
  (match Registry.resolve_lane registry ~lane_id:keyed with
   | Ok resolved ->
     check (list string) "the other mandatory lane works" [ slot Luna ]
       (List.map Registry.lane_slot_id resolved.slots)
   | Error _ -> failf "lane %s must resolve" keyed)

let comes_up ~path =
  match Runtime.init_default_degraded_report ~config_path:path with
  | Ok (Runtime.Initialized | Initialized_degraded _) -> ()
  | Error error ->
    failf "boot must not refuse the file: %s" (Runtime.strict_init_error_to_string error)

let boots_with_a_lane_left_empty ?mixed_steps ~path ~emptied_steps () =
  let emptied, keyed = two_mandatory_lanes () in
  Fs_compat.save_file path (mixed_runtime_toml ~emptied_steps ?mixed_steps ~emptied ~keyed ());
  comes_up ~path;
  publishes_without ~emptied ~keyed;
  emptied

(* No save leaves a lane that is on without an answer, but an account can be
   taken out of the file by hand. An install and the next save go on without
   the lane as boot does. *)
let test_a_mandatory_lane_nobody_answers_is_excused () =
  with_runtime_fixture @@ fun ~path ~boot:_ ~save ->
  let emptied, keyed = two_mandatory_lanes () in
  let text =
    mixed_runtime_toml
      ~emptied_steps:[ {|{ service = "codex", model = "gpt-5.6-luna" }|} ]
      ~mixed_steps:[ step Luna ]
      ~emptied ~keyed ()
  in
  Fs_compat.save_file path text;
  comes_up ~path;
  publishes_without ~emptied ~keyed;
  Server_runtime_bootstrap.check_exact_output_registry ();
  match save (text ^ "# an unrelated edit\n") with
  | Ok { Runtime.exact_output_registry = Exact_output_registry_replaced; _ } ->
    let registry = Registry.current () |> require_ok "registry after the save" in
    check bool "the lane is unavailable after the save too" true
      (lane_unavailable registry emptied)
  | Ok _ -> fail "the save did not reach the registry"
  | Error detail -> failf "a save beside the lane was refused: %s" detail

let test_a_mandatory_lane_of_a_gap_and_a_turned_off_slot_is_excused () =
  with_runtime_fixture @@ fun ~path ~boot:_ ~save:_ ->
  let emptied =
    boots_with_a_lane_left_empty ~path ~emptied_steps:[ gap_step; turned_off_step ] ()
  in
  (* The install check still refuses the gap, as it refuses any gap. *)
  match
    Server_runtime_bootstrap.check_exact_output_registry ()
  with
  | () -> fail "the install check passed a gap"
  | exception Env_config_core.Config_error detail ->
    check bool "the refusal names the gap slot" true (contains ~needle:gap_slot detail);
    check bool "and not the turned-off slot" false (contains ~needle:turned_off_slot detail);
    check bool "the refusal names the lane" true (contains ~needle:emptied detail)

let test_a_mandatory_lane_of_turned_off_slots_alone_is_excused () =
  with_runtime_fixture @@ fun ~path ~boot:_ ~save:_ ->
  (* No other lane holds a gap here, so the install check judges the lane of
     turned-off slots alone. *)
  let (_ : string) =
    boots_with_a_lane_left_empty ~path ~emptied_steps:[ turned_off_step ]
      ~mixed_steps:[ step Luna ] ()
  in
  (* A slot turned off is shorter on purpose: the install check passes. *)
  Server_runtime_bootstrap.check_exact_output_registry ()

(* Plan admission still refuses a target that reaches it without a body
   deadline -- through a catalog document, or a binding built outside
   runtime.toml. That line is what an operator reads, so it names the
   provider, the key to set and why the connect deadline was not enough;
   "missing_deadline" stays in it as the kind a search finds (#38779). *)
let test_missing_body_deadline_refusal_names_provider_and_key () =
  with_runtime @@ fun _load ->
  let admitted =
    EO.admitted_target_with_max_tokens
      (admitted_declared_target (declared_target ~connect:(Some 17.5) ~body:None))
      4096
  in
  let selected = EO.resolve_target admitted |> require_ok "resolve frozen credential" in
  match EO.admit ~target:selected ~messages requirement with
  | Ok _ -> fail "a target without a body deadline was admitted"
  | Error error ->
    let reason = EO.admission_error_reason error in
    List.iter
      (fun needle ->
         check bool (Printf.sprintf "the refusal says %S" needle) true
           (contains ~needle reason))
      [ "wire_admission_rejected:missing_deadline"
      ; "provider openai-responses declares no whole-request deadline"
      ; Runtime_schema.exact_body_timeout_s_key
      ; Runtime_schema.connect_timeout_s_key
      ; "response headers"
      ]

(* A saved [exact-body-timeout-s] reaches the published Exact target with the
   save, not at the next restart. On 2026-09-24 a key saved at 22:53:59 KST
   answered [applied] while requests kept the boot-time target (#38779). *)
let test_saved_body_deadline_reaches_published_target () =
  with_runtime_fixture @@ fun ~path:_ ~boot ~save ->
  boot (runtime_toml ~connect:None ~body:(Some 91.5) ());
  check (option (float 0.0)) "boot publishes the declared body deadline" (Some 91.5)
    (EO.body_timeout_s (ready (published_target ())));
  let saved = runtime_toml ~connect:None ~body:(Some 55.5) () in
  let save_replacing label =
    match save saved with
    | Ok receipt ->
      (match receipt.Runtime.exact_output_registry with
       | Runtime.Exact_output_registry_replaced -> ()
       | Runtime.Exact_output_registry_unpublished _
       | Runtime.Exact_output_registry_kept _ ->
         failf "%s: the receipt does not name a registry rebuilt from the bindings" label)
    | Error detail -> failf "%s: save refused: %s" label detail
  in
  save_replacing "first save";
  check (option (float 0.0)) "the saved body deadline reaches the published target"
    (Some 55.5) (EO.body_timeout_s (ready (published_target ())));
  (* Saving the same text again rebuilds the registry from the same catalog,
     so its generation does not move. *)
  let fingerprint () =
    Registry.current ()
    |> require_ok "published registry"
    |> Registry.catalog_generation_fingerprint
  in
  let first = fingerprint () in
  save_replacing "second save of the same text";
  check string "the same text keeps the catalog generation" first (fingerprint ())

let test_preview_reports_omissions_without_publishing () =
  with_runtime_fixture @@ fun ~path ~boot ~save ->
  let original = runtime_toml ~connect:None ~body:(Some 91.5) () in
  boot original;
  let published = Registry.current () |> require_ok "published registry" in
  let draft =
    runtime_toml ~connect:None ~body:(Some 91.5)
      ~models:[ Luna; No_catalog_row ]
      ~librarian:(slots [ slot Luna; slot No_catalog_row ])
      ()
  in
  let warnings =
    match Runtime.preview_config_text ~runtime_config_path:path draft with
    | Ok warnings -> warnings
    | Error detail -> failf "the draft is still saveable: %s" detail
  in
  (match warnings with
   | [ warning ] ->
     check bool "names the lane" true (contains ~needle:lane_id warning);
     check bool "names the omitted slot" true (contains ~needle:(slot No_catalog_row) warning)
   | warnings -> failf "expected one omission, got %d" (List.length warnings));
  check string "preview leaves the current file" original (Fs_compat.load_file path);
  let after_preview = Registry.current () |> require_ok "registry after preview" in
  check bool "preview leaves current registry" true (published == after_preview);
  ignore (save draft |> require_ok "save candidate");
  let committed = Registry.current () |> require_ok "registry after save" in
  match Registry.rejected_slots committed with
  | [ { lane_id = "librarian_exact"; slot_id = "openai-responses.no-catalog-row"; _ } ] -> ()
  | _ -> fail "committed registry should omit the exact slot the preview named"

(* The preview judges the edited text's turned-off accounts, not the loaded
   file's. Turning off an account a lane calls drops the slot without a
   sentence, though the loaded file has it on. *)
let test_preview_reads_an_account_the_edit_turns_off () =
  with_runtime_fixture @@ fun ~path ~boot ~save:_ ->
  let text ~enabled =
    runtime_toml ~connect:None ~body:(Some 91.5)
      ~librarian:(steps [ step Luna; step ~account:"second" Luna ])
      ~extra:(second_account ~enabled Luna)
      ()
  in
  boot (text ~enabled:true);
  let draft = text ~enabled:false in
  match Runtime.preview_config_text ~runtime_config_path:path draft with
  | Error detail -> failf "the draft is saveable: %s" detail
  | Ok warnings ->
    check (list string) "a slot the edit turns off has no sentence" [] warnings

(* Turning an account back on that the loaded file has off, for a model the
   catalog has no row for, is a defect of the edited text: the preview names
   the slot, though the loaded file has the account off. *)
let test_preview_names_an_account_the_edit_turns_back_on () =
  with_runtime_fixture @@ fun ~path ~boot ~save:_ ->
  let slot_left_out = slot ~account:"second" No_catalog_row in
  let text ~enabled =
    runtime_toml ~connect:None ~body:(Some 91.5)
      ~librarian:(slots [ slot Luna; slot_left_out ])
      ~extra:(second_account ~enabled No_catalog_row)
      ()
  in
  boot (text ~enabled:false);
  let draft = text ~enabled:true in
  match Runtime.preview_config_text ~runtime_config_path:path draft with
  | Error detail -> failf "the draft is saveable: %s" detail
  | Ok [ warning ] ->
    check bool "the sentence names the slot" true
      (contains ~needle:slot_left_out warning)
  | Ok warnings -> failf "expected one sentence, got %d" (List.length warnings)

(* Every exact lane lists the runtime of [model]: with a model the catalog has
   a row for the registry publishes, and with one it has none for no lane is
   left. *)
let calling ?librarian ?extra ?(body = 91.5) model =
  runtime_toml ~models:[ Terra; model ] ~default:Terra ~lanes_call:(slots [ slot model ])
    ?librarian ?extra ~connect:None ~body:(Some body) ()

(* A save whose text the registry cannot be rebuilt from is refused before the
   write. Keeping the published registry after the write would run requests on
   a binding the file no longer has; withdrawing it would turn the save into
   an outage of every exact lane. Here the text moves every mandatory lane to a
   model the catalog has no row for. *)
let test_save_that_breaks_the_registry_is_refused () =
  with_runtime_fixture @@ fun ~path ~boot ~save ->
  let booted = calling Luna in
  boot booted;
  let before = Registry.current () |> require_ok "published registry" in
  (match save (calling No_catalog_row) with
   | Ok _ -> fail "a save that leaves mandatory exact lanes without a target was applied"
   | Error _ -> ());
  check string "the refused save leaves the file as it was" booted (Fs_compat.load_file path);
  let after = Registry.current () |> require_ok "registry after the refused save" in
  check bool "the refused save leaves the published registry in place" true (before == after);
  (* The preview runs the commit's registry decision, so it refuses too. *)
  match
    Runtime.validate_config_text ~runtime_config_path:path (calling No_catalog_row)
  with
  | Ok () -> fail "the preview promised a save the commit refuses"
  | Error _ -> ()

let require_replaced label (receipt : Runtime.config_commit_receipt) =
  match receipt.exact_output_registry with
  | Runtime.Exact_output_registry_replaced -> ()
  | Runtime.Exact_output_registry_unpublished _
  | Runtime.Exact_output_registry_kept _ ->
    failf "%s: the receipt does not name a registry rebuilt from the bindings" label

(* After a boot whose file did not load, nothing is published. A text no
   registry can be built from says why, in the preview as in the save, and the
   server still leaves the wait: its Keepers have a model. *)
let test_the_first_save_publishes_a_registry_or_says_why () =
  with_runtime_fixture @@ fun ~path ~boot:_ ~save ->
  Fs_compat.save_file path "[runtime]\ndefault = \"gone\"\n";
  Runtime.enter_setup_required
    ~reason:(Runtime_startup_state.Config_invalid { detail = "no order \"gone\"" })
    ();
  let preview text =
    match Runtime.preview_config_text ~runtime_config_path:path text with
    | Ok warnings -> warnings
    | Error detail -> failf "the preview refused a text that loads: %s" detail
  in
  let said = preview (calling No_catalog_row) in
  (match save (calling No_catalog_row) with
   | Ok
       { Runtime.exact_output_registry = Exact_output_registry_unpublished { reason = Some reason }
       ; _
       } ->
     (match said with
      | [ warning ] ->
        check bool "the preview gives the reason of the save" true (contains ~needle:reason warning)
      | warnings -> failf "expected one sentence, got %d" (List.length warnings))
   | Ok _ -> fail "the save does not say why there is no registry"
   | Error detail -> failf "a text that loads was refused: %s" detail);
  check bool "the server no longer waits for a model" false
    (Runtime_startup_state.requires_setup ());
  check (list string) "nothing to say of a text that gives one" [] (preview (calling Luna));
  match save (calling Luna) with
  | Ok receipt -> require_replaced "the first registry" receipt
  | Error detail -> failf "the save that gives a registry was refused: %s" detail

let test_kept_registry_follows_committed_cli () =
  let module Usage = Runtime_provider_usage_window in
  with_runtime_fixture @@ fun ~path ~boot ~save ->
  let cli = "official.claude-sonnet-5-5-high" in
  let login name =
    let file = Filename.concat (Filename.dirname path) (name ^ ".json") in
    Fs_compat.save_file file (Masc_test_deps.antigravity_oauth_fixture name);
    file
  in
  let first = login "first" and second = login "second" in
  let text lanes_call login =
    calling lanes_call ~librarian:(slots [ cli ])
      ~extra:(Printf.sprintf {|
[providers.official]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
credentials = {type = "file", path = %S}
max-concurrent = 1
[runtime.orders.official]
steps = [{ service = "antigravity", model = "claude-sonnet-5-5-high" }]
[runtime.services.antigravity.models.claude-sonnet-5-5-high]
max-context = 8192
|} login)
  in
  let current () =
    Option.get (Runtime.get_runtime_by_id cli) |> Runtime_instance.quota_scope_of_runtime
  in
  boot (text Luna first);
  let scope_left = current () in
  let before = Registry.current () |> require_ok "published registry" in
  let wakes = ref 0 in
  let stop = Registry.subscribe_lane_changes ~lane_id (fun () -> incr wakes) in
  Fun.protect ~finally:stop @@ fun () ->
  Fs_compat.save_file path (text No_catalog_row first);
  let commit () =
    match save (text No_catalog_row second) with
    | Ok { Runtime.exact_output_registry = Exact_output_registry_kept _; _ } -> ()
    | Ok _ -> fail "the existing HTTP catalogue must remain in service"
    | Error detail -> fail detail
  in
  commit ();
  let after = Registry.current () |> require_ok "retained registry" in
  check bool "the admitted HTTP catalogue is unchanged" true (before == after);
  check int "changing the live CLI wakes its retained slot" 1 !wakes;
  commit ();
  check int "the same edit is silent" 1 !wakes;
  let scope = current () in
  let now = Float.ceil (Unix.gettimeofday ()) in
  let usage ~gemini ~other =
    let data = Printf.sprintf
      {|{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[
         {"name":"gemini","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":%d}]},
         {"name":"third","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":%d}]}
       ]}}}|} gemini other in
    let report = Usage.decode_antigravity_usage (Yojson.Safe.from_string data)
      |> require_ok "usage" in
    { report with windows = List.map (fun (w : Usage.window) ->
        { w with resets_at = Some (int_of_float now + 3600) }) report.windows }
  in
  Usage.record ~scope:scope_left ~observed_at:now (usage ~gemini:1 ~other:0);
  check int "a report on the login it left cannot wake the rebound slot" 1 !wakes;
  Usage.record ~scope ~observed_at:(now +. 1.) (usage ~gemini:1 ~other:0);
  check int "the current login can hold the CLI" 2 !wakes;
  Usage.restore ~scope ~now:(now +. 2.) [now +. 2., usage ~gemini:1 ~other:1];
  check int "the recovered CLI wakes exactly once" 3 !wakes
;;

(* When the file on disk does not rebuild the registry either, the fault is
   not the new text's: the save goes through, the published registry stays,
   and the receipt says it was kept. Refusing would block every keeper
   assignment until someone edits the file by hand. *)
let test_save_over_a_file_that_already_breaks_the_registry_keeps_it () =
  with_runtime_fixture @@ fun ~path ~boot ~save ->
  boot (calling Luna);
  let before = Registry.current () |> require_ok "published registry" in
  let broken body = calling ~body No_catalog_row in
  (* Written behind the server's back, as a hand edit would be. *)
  Fs_compat.save_file path (broken 91.5);
  let next = broken 55.5 in
  (match Runtime.validate_config_text ~runtime_config_path:path next with
   | Ok () -> ()
   | Error detail -> failf "the preview refused a save the commit accepts: %s" detail);
  (match save next with
   | Ok receipt ->
     (match receipt.Runtime.exact_output_registry with
      | Runtime.Exact_output_registry_kept
          { reason = Registry.Required_lane_unavailable _ } -> ()
      | Runtime.Exact_output_registry_kept { reason } ->
        failf "kept for an unexpected reason: %s"
          (Registry.publication_error_to_string reason)
      | Runtime.Exact_output_registry_replaced
      | Runtime.Exact_output_registry_unpublished _ ->
        fail "the receipt claims a registry the text does not rebuild")
   | Error detail -> failf "a save over an already broken file was refused: %s" detail);
  check string "the save reaches the file" next (Fs_compat.load_file path);
  let after = Registry.current () |> require_ok "registry after the save" in
  check bool "the published registry is kept" true (before == after);
  (* Health says the kept registry no longer matches the file, and that the
     next boot will publish none, until a commit replaces it. *)
  let open Yojson.Safe.Util in
  let health = Runtime.startup_report_to_yojson in
  let kept = health () in
  check string "a kept registry makes health degraded" "degraded"
    (kept |> member "status" |> to_string);
  check bool "operator action is required" true
    (kept |> member "operator_action_required" |> to_bool);
  check bool "the reasons name the stale registry" true
    (List.mem (`String "exact_output_registry_stale")
       (kept |> member "operator_action_reasons" |> to_list));
  check bool "the stale registry is described" true
    (kept |> member "exact_output_registry_stale" <> `Null);
  (match save (calling Luna) with
   | Ok receipt ->
     (match receipt.Runtime.exact_output_registry with
      | Runtime.Exact_output_registry_replaced -> ()
      | Runtime.Exact_output_registry_unpublished _ | Runtime.Exact_output_registry_kept _ ->
        fail "the fixing save did not replace the registry")
   | Error detail -> failf "the fixing save was refused: %s" detail);
  let fixed = health () in
  check string "a replacing commit clears the stale registry" "ok"
    (fixed |> member "status" |> to_string);
  check bool "no stale registry is described" true
    (fixed |> member "exact_output_registry_stale" = `Null)

let degradation_status () =
  Runtime.startup_report_to_yojson ()
  |> Yojson.Safe.Util.member "status"
  |> Yojson.Safe.Util.to_string

let selected_slot_ids registry lane =
  match Registry.resolve_lane registry ~lane_id:lane with
  | Ok resolved -> List.map Registry.lane_slot_id resolved.slots
  | Error _ -> []

let first_mandatory_lane () =
  match Standalone_lane.required_ids with
  | lane :: _ -> lane
  | [] -> fail "no mandatory exact-output lane"

(* Boot with a provider that has only [connect-timeout-s]: every lane is all
   gaps, so every lane is emptied and excused, and the registry publishes
   with each lane unavailable. Saving the key rebuilds the registry in the
   same commit: the emptied mandatory lane is required again and admitted,
   and the startup report goes back to ok (#38779). *)
let test_saving_the_key_restores_an_emptied_mandatory_lane () =
  with_runtime_fixture @@ fun ~path:_ ~boot ~save ->
  let mandatory = first_mandatory_lane () in
  boot (runtime_toml ~connect:(Some 17.5) ~body:None ());
  let booted = Registry.current () |> require_ok "a gap-only boot publishes" in
  check bool "the emptied mandatory lane is unavailable" true
    (lane_unavailable booted mandatory);
  check string "the startup report is degraded" "degraded" (degradation_status ());
  (match save (runtime_toml ~connect:(Some 17.5) ~body:(Some 91.5) ()) with
   | Ok receipt -> require_replaced "saving the key" receipt
   | Error detail -> failf "saving the key was refused: %s" detail);
  let saved = Registry.current () |> require_ok "registry after the save" in
  check (list string) "the mandatory lane admits the keyed slot"
    [ slot Luna ] (selected_slot_ids saved mandatory);
  check (option (float 0.0)) "the Librarian target carries the saved deadline"
    (Some 91.5) (EO.body_timeout_s (ready (published_target ())));
  check int "no gap is left" 0 (List.length (Runtime.exact_slot_body_deadline_gaps ()));
  check string "the startup report is ok in the same commit" "ok" (degradation_status ())

(* The Librarian lane has a gap slot and a keyed slot; the mandatory lanes are
   keyed. A save that does not touch the gap keeps it: the startup report
   still names it and the rebuilt registry still leaves the slot out. *)
let gap_beside_keyed_toml ?(mandatory = steps [ step Luna ]) ?(trailer = "") () =
  Printf.sprintf {|[runtime]
default = "luna"

%s
%s
[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
%s = 91.5
[providers.openai-responses.credentials]
type = "env"
key = "OPENAI_API_KEY"
%s
%s%s|}
    (String.concat "\n"
       (List.map (fun lane -> lane_table lane mandatory) Standalone_lane.required_ids))
    (lane_table lane_id (steps [ gap_step; step Luna ]))
    Runtime_schema.exact_body_timeout_s_key
    (order (order_name Luna) [ step Luna ])
    account_without_deadline
    trailer

(* The save refusal and the runtime listing read one predicate: a configured
   HTTP runtime whose provider declares no exact-body-timeout-s is a gap, and
   a keyed one is not. *)
let test_listing_and_refusal_share_the_gap_predicate () =
  with_runtime_fixture @@ fun ~path:_ ~boot ~save:_ ->
  boot (gap_beside_keyed_toml ());
  let runtime id =
    match
      List.find_opt
        (fun (r : Runtime_instance.t) -> String.equal r.id id)
        (Runtime.get_runtimes ())
    with
    | Some r -> r
    | None -> Alcotest.failf "runtime %s is not loaded" id
  in
  let lacks id = Runtime.exact_slot_lacks_body_deadline (runtime id) in
  check bool "the provider without a body deadline is a gap" true
    (lacks gap_slot);
  check bool "the keyed provider is not" false (lacks (slot Luna));
  check (list string) "the same predicate drives the recorded gap" [ gap_slot ]
    (List.map
       (fun (gap : Runtime_config_error.exact_slot_body_deadline_gap) -> gap.slot_id)
       (Runtime.exact_slot_body_deadline_gaps ()))

let test_an_unrelated_save_keeps_an_existing_gap () =
  with_runtime_fixture @@ fun ~path:_ ~boot ~save ->
  boot (gap_beside_keyed_toml ());
  let gap_slots () =
    List.map
      (fun (gap : Runtime_config_error.exact_slot_body_deadline_gap) -> (Runtime_schema.exact_lane_key gap.owner), gap.slot_id)
      (Runtime.exact_slot_body_deadline_gaps ())
  in
  check (list (pair string string)) "boot records the gap" [ lane_id, gap_slot ]
    (gap_slots ());
  (match save (gap_beside_keyed_toml ~trailer:"# an unrelated edit\n" ()) with
   | Ok receipt -> require_replaced "an unrelated save" receipt
   | Error detail -> failf "a save that keeps an existing gap was refused: %s" detail);
  check (list (pair string string)) "the startup report still names the gap"
    [ lane_id, gap_slot ] (gap_slots ());
  check string "the startup report stays degraded" "degraded" (degradation_status ());
  let registry = Registry.current () |> require_ok "registry after the save" in
  check (list string) "the rebuilt Librarian lane admits only the keyed slot"
    [ slot Luna ] (selected_slot_ids registry lane_id);
  check bool "the gap slot stays out of the rebuilt registry" true
    (List.exists
       (fun (slot : Registry.rejected_slot) ->
          String.equal slot.lane_id lane_id
          && String.equal slot.slot_id gap_slot)
       (Registry.rejected_slots registry))

(* The file on disk has only gaps as faults, so it rebuilds the registry. A
   text that breaks the registry -- no runtime has the id every mandatory lane
   lists -- is this text's fault and is refused. *)
let test_a_break_over_a_gap_only_file_is_refused () =
  with_runtime_fixture @@ fun ~path ~boot ~save ->
  let booted = gap_beside_keyed_toml () in
  boot booted;
  let before = Registry.current () |> require_ok "published registry" in
  (match save (gap_beside_keyed_toml ~mandatory:(slots [ slot Terra ]) ()) with
   | Ok _ -> fail "a text that empties the mandatory lanes was committed"
   | Error _ -> ());
  check string "the file is unchanged" booted (Fs_compat.load_file path);
  let after = Registry.current () |> require_ok "registry after the refusal" in
  check bool "the registry is unchanged" true (before == after)

(* A save that adds a gap is refused through the writer itself, before
   anything is written. *)
let test_a_save_that_adds_a_gap_is_refused () =
  with_runtime_fixture @@ fun ~path ~boot ~save ->
  let booted = runtime_toml ~connect:(Some 17.5) ~body:(Some 91.5) () in
  boot booted;
  (match save (runtime_toml ~connect:(Some 17.5) ~body:None ()) with
   | Ok _ -> fail "a save that adds a gap was committed"
   | Error detail ->
     check bool "the refusal names the key" true
       (contains ~needle:Runtime_schema.exact_body_timeout_s_key detail));
  check string "the file is unchanged" booted (Fs_compat.load_file path)

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  run "Exact runtime deadline"
    [ "declaration", [
        test_case "body-only declaration reaches actual Exact projection" `Quick
          test_body_only_declaration_reaches_exact;
        test_case "connection and body deadlines remain independent and frozen" `Quick
          test_deadlines_are_independent_and_frozen;
        test_case "connect-only declaration is left out at boot" `Quick
          test_connect_only_declaration_is_left_out_at_boot;
        test_case "an add-on lane slot without a body deadline is named" `Quick
          test_an_addon_lane_slot_without_a_body_deadline_is_named;
        test_case "a lane emptied by gaps is unavailable alone" `Quick
          test_a_lane_emptied_by_gaps_is_unavailable_alone;
        test_case "a mandatory lane of a gap and a turned-off slot is excused" `Quick
          test_a_mandatory_lane_of_a_gap_and_a_turned_off_slot_is_excused;
        test_case "a mandatory lane of turned-off slots alone is excused" `Quick
          test_a_mandatory_lane_of_turned_off_slots_alone_is_excused;
        test_case "a mandatory lane nobody answers is excused" `Quick
          test_a_mandatory_lane_nobody_answers_is_excused;
        test_case "missing body deadline refusal names provider and key" `Quick
          test_missing_body_deadline_refusal_names_provider_and_key ];
      "config commit", [
        test_case "a saved body deadline reaches the published target" `Quick
          test_saved_body_deadline_reaches_published_target;
        test_case "a saveable preview names the omitted slot without publishing" `Quick
          test_preview_reports_omissions_without_publishing;
        test_case "the preview reads an account the edit turns off" `Quick
          test_preview_reads_an_account_the_edit_turns_off;
        test_case "the preview names an account the edit turns back on" `Quick
          test_preview_names_an_account_the_edit_turns_back_on;
        test_case "a save that breaks the registry is refused before the write" `Quick
          test_save_that_breaks_the_registry_is_refused;
        test_case "a save over a file that already breaks the registry keeps it" `Quick
          test_save_over_a_file_that_already_breaks_the_registry_keeps_it;
        test_case "the first save publishes a registry or says why" `Quick
          test_the_first_save_publishes_a_registry_or_says_why;
        test_case "kept HTTP registry observes current CLI bindings" `Quick
          test_kept_registry_follows_committed_cli;
        test_case "saving the key restores an emptied mandatory lane" `Quick
          test_saving_the_key_restores_an_emptied_mandatory_lane;
        test_case "listing and refusal share the gap predicate" `Quick
          test_listing_and_refusal_share_the_gap_predicate;
        test_case "an unrelated save keeps an existing gap" `Quick
          test_an_unrelated_save_keeps_an_existing_gap;
        test_case "a break over a gap-only file is refused" `Quick
          test_a_break_over_a_gap_only_file_is_refused;
        test_case "a save that adds a gap is refused" `Quick
          test_a_save_that_adds_a_gap_is_refused ] ]
