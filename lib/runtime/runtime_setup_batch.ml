type revision = Revision of string
type error = Invalid_selection | Invalid_configuration | Changed_configuration
  | Configuration_unavailable
  | Model_conflict of string
  | Child_not_started of Process_eio.spawn_refusal
  | Validation_failed of { completion : Process_eio.completion; stderr : string }
  | Commit_refused of string
  | Verification_failed of { runtime_id : string; code : string; message : string; detail : string option }
  | Verification_unreadable of { runtime_id : string; completion : Process_eio.completion; stderr : string; reason : string }
  | Write_failed of string | Lock_unavailable
  | Commit_unobserved of string
type usage_limited = { runtime_id : string; code : string }
type readiness =
  | Not_probed
  | Verified
  | Usage_limited of usage_limited * usage_limited list
  | Partly_checked of { limited : usage_limited list; not_rechecked : string list }
type receipt = { runtime_id:string; runtime_ids:string list; models:string list;
                 readiness:readiness; commit:Runtime.Config_commit_wire.t }
open Result.Syntax
let completion_text = function
  | Process_eio.Child_status (Unix.WEXITED code) -> Printf.sprintf "exit %d" code
  | Process_eio.Child_status ((Unix.WSIGNALED _ | Unix.WSTOPPED _) as status) ->
    Process_exit_text.of_status status
  | Process_eio.Deadline_expired origin -> "timed out during " ^ Timeout_origin.to_label origin
  | Process_eio.Runner_failed -> "no child status observed"
let with_detail = function
  | None -> "" | Some detail -> (match String.trim detail with "" -> "" | detail -> ": " ^ detail)
let child_detail stderr = match String.trim stderr with "" -> None | text -> Some text
let error_message = function
  | Invalid_selection -> "Select a default from the selected runtimes."
  | Invalid_configuration -> "The workspace runtime configuration is invalid."
  | Changed_configuration -> "Configuration changed; refresh the selection before saving."
  | Configuration_unavailable -> "The workspace configuration could not be read."
  | Model_conflict model_key ->
    Printf.sprintf
      "runtime.toml already declares [models.%s] with settings that differ from \
       the selected model specification."
      model_key
  | Child_not_started refusal ->
    "The MASC executable could not be started for stage validation: " ^ Process_eio.spawn_refusal_to_string refusal
  (* The child's stderr is its log, several lines long, and stays out of this
     one-line summary: {!error_detail} carries it. A summary with a newline in
     it was dropped whole by the setup screen, which then said only that setup
     did not finish. *)
  | Validation_failed { completion; stderr = _ } ->
    Printf.sprintf "Selected runtime configuration did not pass validation (%s)" (completion_text completion)
  (* The staged child validated this same text, so a refusal here means the
     commit's validation disagrees with the child's -- an operator-fixable
     configuration problem, not a write failure. The reason stays in
     {!error_detail}: like the child's stderr it can run to several lines the
     setup screen would drop. *)
  | Commit_refused _ ->
    "Selected runtime configuration was refused when it was saved"
  | Verification_failed { runtime_id; code; detail } ->
    Printf.sprintf "Runtime %S did not pass response and tool verification (%s)%s" runtime_id code (with_detail detail)
  | Verification_unreadable { runtime_id; completion; stderr = _; reason } ->
    Printf.sprintf "Runtime %S verification returned no readable report (%s; %s)" runtime_id (completion_text completion) reason
  | Write_failed _ -> "Configuration could not be saved; the previous configuration is unchanged."
  | Lock_unavailable -> "Another configuration operation is active; retry after it finishes."
  | Commit_unobserved _ ->
    "Whether the workspace's running server saved the configuration is unknown; inspect the workspace before retrying."
let error_detail = function
  | Validation_failed { stderr; _ } | Verification_unreadable { stderr; _ } -> child_detail stderr
  | Commit_refused reason | Write_failed reason | Commit_unobserved reason -> child_detail reason
  | Invalid_selection | Invalid_configuration | Changed_configuration | Configuration_unavailable
  | Model_conflict _ | Child_not_started _ | Verification_failed _ | Lock_unavailable -> None
let revision_to_string (Revision value) = value
let revision_of_string value =
  if String.length value = 64 && String.for_all (function '0'..'9'|'a'..'f' -> true | _ -> false) value
  then Ok (Revision value) else Error Changed_configuration
let safe_id value = value <> "" && String.trim value = value
  && not (String.exists (function '\000'..'\031'|'\127' -> true | _ -> false) value)
let unique values = List.fold_left (fun acc v -> if List.mem v acc then acc else acc @ [v]) [] values
let paths base =
  let config = Filename.concat (Common.masc_dir_from_base_path ~base_path:base) "config" in
  config, Filename.concat config Config_dir_resolver.runtime_toml_filename
let read root path =
  match Fs_compat.load_owned_regular_file_with_snapshot ~ownership_root:root path with
  | Ok value -> Ok value | Error _ -> Error Configuration_unavailable
let snapshot base =
  let root,runtime = paths base in
  let* first = read root runtime in
  match first with None -> Error Configuration_unavailable | Some _ -> Ok first
let content = function None -> "" | Some (file:Fs_compat.owned_regular_file_contents) -> file.content
let revision_of_item item =
  Revision (Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string (`List [item])))))
let revision first =
  revision_of_item
    (match first with None -> `Null | Some (file:Fs_compat.owned_regular_file_contents) -> `String file.content)
(* The setup revision of a runtime.toml text, as {!observe} computes it from the file. *)
let revision_of_text text = revision_of_item (`String text)
let same_file a b = match a,b with
  | None,None -> true
  | Some (a:Fs_compat.owned_regular_file_contents),Some (b:Fs_compat.owned_regular_file_contents) -> a.content=b.content
    && Fs_compat.equal_owned_regular_file_snapshot a.snapshot b.snapshot
  | _ -> false
let same a c = same_file a c
let io action = try action () with Unix.Unix_error _ | Sys_error _ -> Error Configuration_unavailable
let observe_inventory ~base_path = io (fun () ->
  let base=Unix.realpath base_path in
  let* files=snapshot base in
  let _,path=paths base in
  Ok (revision files,Runtime.config_observation ~path (content files)))
let observe ~base_path = observe_inventory ~base_path |> Result.map fst
let run ~binary args =
  Process_eio.run_argv_observed (binary :: args)
  |> Result.map_error (fun refusal -> Child_not_started refusal)
let validate ~binary args =
  let* completion, _, stderr = run ~binary args in
  match completion with
  | Process_eio.Child_status (Unix.WEXITED 0) -> Ok ()
  | Process_eio.Child_status (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _)
  | Process_eio.Deadline_expired _ | Process_eio.Runner_failed ->
    Error (Validation_failed { completion; stderr })
(* A spent quota or a rate limit is the provider answering for the account and
   declining for its usage. The probe could not show the response and tool
   path, but nothing says the selection is wrong, so the runtime is published
   and reported unmeasured. Every other failure refuses the save. *)
let usage_limit (failure : Runtime_verification.failure) =
  match failure with
  | Runtime_verification.(Rate_limited _ | Quota_exhausted _) -> true
  | Runtime_verification.(Unavailable _ | Provider_overloaded _ | Provider_auth_refused _
    | Key_refused _
    | Provider_unreachable _ | Model_not_found _ | Provider_rejected _ | Timed_out
    | Tool_not_called | Tool_result_not_consumed | Empty_response | Model_unreported) -> false
type probe = Probe_verified | Probe_usage_limited of usage_limited
(* A report can reach the pipe before its writer dies. In particular, a usage
   limit permits publication only after the verifier itself finishes normally. *)
let verification ~binary ~base ~requested_model id =
  let* completion, stdout, stderr = run ~binary ["runtime-verify";"--base-path";base;id] in
  let unreadable reason =
    Error (Verification_unreadable { runtime_id = id; completion; stderr; reason }) in
  let report = match Yojson.Safe.from_string stdout with
    | json -> Runtime_verification.of_json json
    | exception Yojson.Json_error reason -> Error ("stdout is not JSON: " ^ reason) in
  match report with
  | Error reason -> unreadable reason
  | Ok (Runtime_verification.Measured { runtime_id; _ } | Runtime_verification.Unmeasured { runtime_id; _ })
    when not (String.equal runtime_id id) ->
    unreadable (Printf.sprintf "the report names runtime %S" runtime_id)
  | Ok (Runtime_verification.Measured result)
    when not (String.equal result.selected_model requested_model) ->
    unreadable "the report was for a different model selection"
  | Ok report when completion <> Process_eio.Child_status (Unix.WEXITED (Runtime_verification.report_exit_code report)) ->
    unreadable "the verifier did not exit as reported"
  | Ok (Runtime_verification.Measured { Runtime_verification.failure = None; _ }) -> Ok Probe_verified
  | Ok (Runtime_verification.Measured { Runtime_verification.failure = Some failure; _ }) ->
    let code = Runtime_verification.failure_code failure
    and message = Runtime_verification.failure_message failure
    and detail = Runtime_verification.failure_detail failure in
    if usage_limit failure then Ok (Probe_usage_limited { runtime_id = id; code })
    else Error (Verification_failed { runtime_id = id; code; message; detail })
  | Ok (Runtime_verification.Unmeasured { Runtime_verification.code; detail; message; runtime_id = _ }) ->
    Error (Verification_failed { runtime_id = id; code; message; detail })
let write path mode text =
  Fs_compat.write_file_atomic_strict_staged path ~write:(fun channel ->
    Unix.fchmod (Unix.descr_of_out_channel channel) mode;
    output_string channel text)
let mode = function None -> 0o600 | Some (file:Fs_compat.owned_regular_file_contents) -> file.snapshot.permissions
let with_stage action =
  Eio.Switch.run (fun sw ->
    let root = Filename.temp_dir "masc-runtime-setup-" "" |> Unix.realpath in
    Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree root);
    let masc = Common.masc_dir_from_base_path ~base_path:root in
    Unix.mkdir masc 0o700;
    Unix.mkdir (Filename.concat masc "config") 0o700;
    action root)
(* A runtime already bound in runtime.toml is not called again just because it
   sits in the selected chain: its result would not change what this save
   writes. Two kinds are probed: runtimes this save adds, and the runtime that
   becomes the chain's first call when it was not the first call before. *)
module Ids = Set.Make (String)

let probes ~existing ~previous_primary ~primary selected =
  let saved = Ids.of_list existing in
  List.partition (fun id ->
    not (Ids.mem id saved)
    || (String.equal id primary && previous_primary <> Some id)) selected

(* Resolve the verifier's input from the same validated bytes the writer
   publishes. Runtime ids include the binding key, which may have expanded
   from an effort list and need not contain the model's API name. *)
let probe_models staged ids =
  let module Index = Runtime_declaration_index in
  let* config = Runtime_toml.parse_string (content staged)
    |> Result.map_error (fun _ -> Invalid_configuration) in
  let providers = Index.make ~key:(fun (p : Runtime_schema.provider) -> p.id) config.providers in
  let bindings = Index.make ~key:Runtime_schema.binding_key config.bindings in
  let resolve id =
    match Index.matching bindings id with
    | [binding] when binding.enabled ->
      (match Index.matching providers binding.provider_id, Runtime_schema.model_of_binding config binding with
       | [provider], Some model when provider.enabled -> Ok (id, Runtime_verification.selected_model ~provider ~model)
       | _ -> Error Invalid_configuration)
    | _ -> Error Invalid_selection
  in
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | id :: rest -> let* target = resolve id in collect (target :: acc) rest
  in
  collect [] ids

(* What a save writes, decided from the text it starts from: the revision is
   compared, the selection resolved against the text's providers and rendered. *)
type prepared = { runtime_text : string; specs : Runtime_setup_spec.t list;
                  existing : string list; previous_primary : string option }
let prepare ~original_text ~expected_revision ~specs ~selected =
  if revision_of_text original_text <> expected_revision then Error Changed_configuration else
  let* parsed = match Runtime_toml.parse_string original_text with
    | Ok value -> Ok value | Error _ -> Error Invalid_configuration in
  let rec resolve_specs = function
    | [] -> Ok []
    | spec :: rest ->
      let* spec = Runtime_setup_spec.resolve_provider spec parsed.providers
        |> Result.map_error (fun _ -> Invalid_selection) in
      let* rest = resolve_specs rest in Ok (spec :: rest) in
  let* specs = resolve_specs specs in
  let rec consistent_selections previous = function
    | [] -> Ok ()
    | spec :: rest ->
      let provider_id = Runtime_setup_spec.provider_id spec in
      let runtime_id = (Runtime_setup_spec.render spec).runtime_id in
      if List.for_all (fun (other,other_runtime_id) ->
          (Runtime_setup_spec.provider_id other <> provider_id
           || Runtime_setup_spec.same_connection spec other)
          && (other_runtime_id <> runtime_id || Runtime_setup_spec.same_selection spec other)) previous
      then consistent_selections ((spec,runtime_id) :: previous) rest
      else Error Invalid_selection in
  let* () = consistent_selections [] specs in
  let* () = if List.for_all (fun spec -> Runtime_setup_spec.matches_existing_selection spec parsed) specs
    then Ok () else Error Invalid_selection in
  let existing = List.map Runtime_instance.id_of_binding parsed.Runtime_schema.bindings in
  let previous_primary = parsed.Runtime_schema.default_runtime_id in
  let providers = List.map (fun (provider:Runtime_schema.provider) -> provider.id) parsed.providers in
  let existing_models = parsed.Runtime_schema.models in
  let bound_providers = List.filter_map (fun (binding:Runtime_schema.binding) ->
    if binding.enabled then Some binding.provider_id else None) parsed.bindings in
  (* One account has one provider section, even when this save selects several
     models or context variants. Multiple accounts sharing an identical model
     declaration reuse one [models.<model_key>] table instead of duplicating it.
     Subsequent saves append only their new model/binding; existing provider
     settings remain the operator's values. *)
  let* _, _, _, added_providers, additions =
    List.fold_left
      (fun acc_res spec ->
        let* providers, declared_models, bound_providers, added_providers, acc = acc_res in
        let provider = Runtime_setup_spec.provider_id spec in
        let preview =
          Runtime_setup_spec.render ~include_provider:false ~include_model:false spec
        in
        if List.mem preview.runtime_id existing
           || List.exists (fun (r:Runtime_setup_spec.rendered) -> r.runtime_id = preview.runtime_id) acc
        then Ok (providers, declared_models, bound_providers, added_providers, acc)
        else
          let* include_model =
            match
              List.find_opt
                (fun (m : Runtime_schema.model_spec) -> String.equal m.id preview.model_key)
                existing_models
            with
            | Some model when Runtime_setup_spec.model_matches_spec spec model -> Ok false
            | Some _ -> Error (Model_conflict preview.model_key)
            | None ->
              (match List.assoc_opt preview.model_key declared_models with
               | None -> Ok true
               | Some prior when Runtime_setup_spec.same_model_declaration spec prior -> Ok false
               | Some _ -> Error (Model_conflict preview.model_key))
          in
          let row =
            Runtime_setup_spec.render
              ~include_provider:(not (List.mem provider providers))
              ~include_model
              ~wizard_default:(not (List.mem provider bound_providers))
              spec
          in
          let declared_models =
            if include_model then (row.model_key, spec) :: declared_models
            else declared_models
          in
          Ok (provider :: providers, declared_models, provider :: bound_providers,
              provider :: added_providers, acc @ [row]))
      (Ok (providers, [], bound_providers, [], []))
      specs
  in
  let available = existing @ List.map (fun (r:Runtime_setup_spec.rendered) -> r.runtime_id) additions in
  if not (List.for_all (fun id -> List.mem id available) selected) then Error Invalid_selection else
  let added = String.concat "" (List.map (fun (r:Runtime_setup_spec.rendered) -> r.runtime_toml) additions) in
  (* Freeze the wizard's already resolved choice before adding candidates.
     A sole enabled binding (or the provider-owned workspace default) was a
     real choice without a flag; expansion must not make it ambiguous. A
     runtime a step of an order made has no table to carry the flag, and
     writing one would declare the runtime a second time. *)
  let* preserved = List.fold_left (fun result (provider:Runtime_schema.provider) ->
    let* text = result in
    if not (List.mem provider.id added_providers) then Ok text else
    match Runtime_wizard_inventory.binding_for_provider parsed provider with
    | Ok { wizard_default = false; spec = None; provider_id; model_id; _ } ->
        Toml_line_editor.edit_nested_scalar text ~path:[provider_id; model_id]
          ~key:"wizard-default" ~value:(Some (Bool true))
        |> Result.map_error (fun _ -> Invalid_configuration)
    | Ok { wizard_default = true; _ } | Ok { spec = Some _; _ } | Error _ ->
        Ok text) (Ok original_text) parsed.providers in
  let runtime_text = preserved ^ (if added="" then "" else "\n" ^ added) in
  Ok { runtime_text; specs; existing; previous_primary }

(* The prepared text validated by a MASC child in a scratch workspace, and the
   selected runtimes probed there when [verify]: what is published, and how
   ready it was found. *)
let stage_validated ~binary ~verify ~selected { runtime_text; specs = _; existing; previous_primary } =
  with_stage (fun stage ->
    let _,runtime = paths stage in
    let stage_write path text = match write path 0o600 text with
      | Ok () -> Ok () | Error _ -> Error Configuration_unavailable in
    let* () = stage_write runtime runtime_text in
    match selected with
    | [] -> Error Invalid_selection
    | primary::fallbacks ->
      let args = ["runtime-default-set";"--base-path";stage;primary;"--setup-lanes"]
        @ List.concat_map (fun id -> ["--fallback-runtime";id]) fallbacks in
      let* () = validate ~binary args in
      let* staged = snapshot stage in
      if not verify then Ok (content staged, Not_probed) else
      let to_probe, not_rechecked = probes ~existing ~previous_primary ~primary selected in
      let rec check limited = function
        | [] -> Ok (List.rev limited)
        | (id, requested_model) :: tail ->
          let* probe = verification ~binary ~base:stage ~requested_model id in
          check (match probe with Probe_verified -> limited | Probe_usage_limited row -> row :: limited) tail
      in
      let* limited = match to_probe with
        | [] -> Ok []
        | _ :: _ ->
          let* targets = probe_models staged to_probe in
          let* limited = check [] targets in
          let* current = snapshot stage in
          if same staged current then Ok limited else Error Changed_configuration
      in
      let readiness = match limited, not_rechecked with
        | [], [] -> Verified
        | first :: rest, [] -> Usage_limited (first, rest)
        | _, _ :: _ -> Partly_checked { limited; not_rechecked }
      in
      Ok (content staged, readiness))

let receipt_of ~specs ~selected ~readiness commit =
  match selected with
  | [] -> Error Invalid_selection
  | primary::_ ->
    Ok {runtime_id=primary;runtime_ids=selected;
      models=List.map Runtime_setup_spec.model_id specs; readiness; commit}

let configure_locked ~replace_file ~binary ~base ~expected_revision ~specs ~selected ~verify =
  let* original = snapshot base in
  let first = original in
  let* prepared = prepare ~original_text:(content first) ~expected_revision ~specs ~selected in
  let* (validated, readiness) = stage_validated ~binary ~verify ~selected prepared in
  let* current = snapshot base in
  if not (same original current) then Error Changed_configuration else
  let _,runtime = paths base in
  (* The write goes through the same commit every routing edit uses, so the
     registry this process serves carries the account the moment the rename
     lands; a plain file replacement here left the published runtime list at
     its boot-time snapshot until a restart (task-2054). The staged child
     validated this text; the commit re-runs the same validation in-process.
     [first] keeps the file's original mode on the replacement. *)
  let* commit = Eio.Cancel.protect (fun () ->
    Runtime.commit_config_text_locked
      ~replace_file:(fun path text -> replace_file path (mode first) text)
      ~runtime_config_path:runtime validated
    |> Result.map_error (function
        | Runtime.Config_commit_refused reason -> Commit_refused reason
        | Runtime.Config_commit_write_failed failure ->
          Write_failed (Fs_compat.atomic_replace_failure_to_string failure))) in
  receipt_of ~specs:prepared.specs ~selected ~readiness
    (Runtime.Config_commit_wire.of_receipt commit)

let configure_with_replace_file ~with_lock ~replace_file ~binary ~base_path ~expected_revision ~specs ~runtime_ids ~default_runtime_id ~verify () =
  if runtime_ids=[] || not (List.for_all safe_id runtime_ids)
     || not (List.mem default_runtime_id runtime_ids) then Error Invalid_selection else
  io (fun () ->
    let base = Unix.realpath base_path and binary = Unix.realpath binary in
    let _,runtime = paths base in
    let selected = default_runtime_id :: List.filter ((<>) default_runtime_id) (unique runtime_ids) in
    (* Keep typed operation failures separate from the lock's string diagnostics. *)
    match with_lock ~runtime_config_path:runtime (fun () ->
      configure_locked ~replace_file ~binary ~base ~expected_revision ~specs ~selected ~verify) with
    | Ok {Runtime.value=Ok receipt; warnings} ->
        Ok {receipt with commit=Runtime.Config_commit_wire.attach_lock_warnings warnings receipt.commit}
    | Ok {Runtime.value=Error error; _} -> Error error
    | Error _ -> Error Lock_unavailable)
let configure ~binary ~base_path ~expected_revision
    ~specs ~runtime_ids ~default_runtime_id ~verify () =
  configure_with_replace_file ~with_lock:Runtime.with_config_lock_observed ~replace_file:write
    ~binary ~base_path ~expected_revision ~specs ~runtime_ids ~default_runtime_id ~verify ()
(* {!configure} for a workspace whose running server is the writer (RFC-0482
   §3.2): decided against the text the server holds, staged and validated
   here, and published by [commit]. No local lock is held; [commit] refuses a
   text that moved since [original_text]. *)
let configure_text ~binary ~original_text ~expected_revision ~specs ~runtime_ids
    ~default_runtime_id ~verify ~commit () =
  if runtime_ids=[] || not (List.for_all safe_id runtime_ids)
     || not (List.mem default_runtime_id runtime_ids) then Error Invalid_selection else
  io (fun () ->
    let binary = Unix.realpath binary in
    let selected = default_runtime_id :: List.filter ((<>) default_runtime_id) (unique runtime_ids) in
    let* prepared = prepare ~original_text ~expected_revision ~specs ~selected in
    let* (validated, readiness) = stage_validated ~binary ~verify ~selected prepared in
    let* committed = Eio.Cancel.protect (fun () -> commit validated) in
    receipt_of ~specs:prepared.specs ~selected ~readiness committed)
let commit_of_answer body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error detail -> Error ("the answer is not JSON: " ^ detail)
  | `Assoc fields ->
    (match List.assoc_opt "commit" fields with
     | Some commit -> Runtime.Config_commit_wire.of_yojson commit
     | None -> Error "the answer carries no commit")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "the answer is not an object"
let usage_limited_json (row : usage_limited) = `Assoc [
  "runtime_id",`String row.runtime_id;"code",`String row.code]
let receipt_json receipt =
  let { Runtime.Config_commit_wire.source_revision; order; durability; lock_warnings;
        ignored_legacy_keys = _ } = receipt.commit in
  `Assoc ([
  "runtime_id",`String receipt.runtime_id;
  "runtime_ids",`List (List.map (fun s -> `String s) receipt.runtime_ids);
  "models",`List (List.map (fun s -> `String s) receipt.models);
  "configured",`Bool true;"validation",`String "passed";
  "commit",`Assoc [
    "source_revision",`String (Runtime.config_source_revision_to_string source_revision);
    "order",`String (Runtime.config_commit_order_to_string order);
    "durability",`String (match durability with Runtime.Durable -> "durable" | Durability_unconfirmed _ -> "unconfirmed");
    "warnings",`List (List.map (fun warning ->
      `Assoc ["code",`String (Runtime.config_lock_warning_code warning)]) lock_warnings)]]
  @ match receipt.readiness with
    | Verified -> ["readiness",`String "verified"]
    | Not_probed -> ["readiness",`String "not_probed"]
    | Partly_checked { limited; not_rechecked } -> ["readiness",`String "partly_checked";
        "unverified",`List (List.map usage_limited_json limited);
        "not_rechecked",`List (List.map (fun id -> `String id) not_rechecked)]
    | Usage_limited (first, rest) -> ["readiness",`String "usage_limited";
        "unverified",`List (List.map usage_limited_json (first :: rest))])

module For_testing = struct
  let configure ?release_failure ~replace_file
      ~binary ~base_path ~expected_revision ~specs ~runtime_ids ~default_runtime_id ~verify () =
    let with_lock = match release_failure with
      | None -> Runtime.with_config_lock_observed
      | Some release_failure -> Runtime.For_testing.with_config_lock_observed_with_release_failure ~release_failure in
    configure_with_replace_file ~with_lock ~replace_file
      ~binary ~base_path ~expected_revision ~specs ~runtime_ids ~default_runtime_id ~verify ()
end
