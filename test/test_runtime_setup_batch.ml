module Batch = Runtime_setup_batch
module Commit = Runtime.Config_commit_wire
let get = function Ok value -> value | Error error -> Alcotest.fail (Batch.error_message error)
(* The commit object as the running server writes it in a save answer: the
   revision is the SHA-256 of the text it saved. *)
let server_revision = String.make 64 'b'
let server_commit_fields = [
  "source_revision",`String server_revision;"order",`String "3";
  "durability",`String "durable";"durability_detail",`Null;
  "warnings",`List [];"ignored_legacy_keys",`List []]
let server_commit = match Commit.of_yojson (`Assoc server_commit_fields) with
  | Ok commit -> commit | Error detail -> Alcotest.fail detail
let text path = In_channel.with_open_bin path In_channel.input_all
let save path value = Out_channel.with_open_bin path (fun out -> output_string out value)
let fixture run =
  Eio_main.run (fun _ -> Eio.Switch.run (fun sw ->
    let base = Filename.temp_dir "masc-batch-test-" "" |> Unix.realpath in
    Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base);
    let masc = Common.masc_dir_from_base_path ~base_path:base in
    Unix.mkdir masc 0o700;
    let config = Filename.concat masc "config" in Unix.mkdir config 0o700;
    let runtime = Filename.concat config "runtime.toml" in
    let spec model = Runtime_setup_spec.of_json (`Assoc [
      "choice",`String "codex";"model",`String model;"max_context",`Int 1024;
      "tools",`Bool true;"streaming",`Bool true]) |> function
      | Ok value -> value | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error) in
    let old = Runtime_setup_spec.render (spec "old-model") in
    let original = "# retained operator comment\n[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String old.runtime_id)
      ^ "\n[runtime.assignments]\nother = " ^ Yojson.Safe.to_string (`String old.runtime_id) ^ "\n" ^ old.runtime_toml in
    save runtime original; Unix.chmod runtime 0o640;
    let binary = Filename.concat base "native-fixture" in
    run base runtime binary spec original))
let verified_report = "print(report(a[3]))"
let fake ?(verify=verified_report) base binary action =
  let python = match Process_eio.run_argv_with_status_split_or_refusal
    ["python3";"-c";"import sys;print(sys.executable)"] with
    | Ok (Unix.WEXITED 0,s,_) -> String.trim s | _ -> Alcotest.fail "Python fixture unavailable" in
  save binary (Printf.sprintf {|#!%s
import json,pathlib,sys,tomllib
base=pathlib.Path(%s)
def report(runtime_id,status='verified',failure=None,model=None):
    if model is None:
        staged=tomllib.loads((config/'runtime.toml').read_text())
        model,=[row['api-name'] for name,row in staged['models'].items()
                for provider in staged['providers'] if provider+'.'+name==a[3]]
    ok=failure is None
    return json.dumps({'schema':'masc.runtime_verification.v1','runtime_id':runtime_id,'model':model,
      'observed_model':'served-alias' if ok else None,'status':status,'checks':{'response':ok,'tool_called':ok,'tool_roundtrip':ok},'failure':failure})
a=sys.argv[1:]
assert a[1]=='--base-path'
stage=pathlib.Path(a[2]); config=stage/'.masc/config'
assert stage!=base
if a[0]=='runtime-default-set':
    tomllib.loads((config/'runtime.toml').read_text())
    if len(a)>4: assert a[4]=='--setup-lanes'
    (base/'selected.json').write_text(json.dumps([a[3]]+a[6::2]))
    (base/'stage-path').write_text(str(stage))
    p=config/'runtime.toml'
    p.write_text(p.read_text()+'\n# native lane writer fixture\n')
    %s
elif a[0]=='runtime-verify':
    with (base/'verified.jsonl').open('a') as f: f.write(json.dumps(a[3])+'\n')
    %s
else: raise AssertionError(a)
|} python (Yojson.Safe.to_string (`String base)) action verify);
  Unix.chmod binary 0o700
let apply base binary specs ids revision verify =
  Batch.configure ~binary ~base_path:base ~expected_revision:revision ~specs
    ~runtime_ids:ids ~default_runtime_id:(List.hd ids) ~verify ()
let test_batch () = fixture (fun base runtime binary spec original ->
  fake base binary "pass";
  let specs = [spec "new-a";spec "new-b"] in
  let ids = List.map (fun s -> (Runtime_setup_spec.render s).runtime_id) specs |> List.rev in
  let revision = get (Batch.observe ~base_path:base) in
  let receipt = get (apply base binary specs ids revision true) in
  Alcotest.check (Alcotest.list Alcotest.string) "explicit ordered primary/fallback" ids receipt.runtime_ids;
  Alcotest.check Alcotest.bool "verified only after both native probes" true (receipt.readiness=Batch.Verified);
  let command_ids = Yojson.Safe.from_file (Filename.concat base "selected.json") |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string in
  Alcotest.check (Alcotest.list Alcotest.string) "native lane/imp writer receives order" ids command_ids;
  Alcotest.check Alcotest.bool "operator prefix and assignment retained" true (String.starts_with ~prefix:original (text runtime));
  Alcotest.check Alcotest.int "original permissions retained" 0o640 (Unix.stat runtime).st_perm;
  Alcotest.check Alcotest.bool "stage removed" false (Sys.file_exists (text (Filename.concat base "stage-path")));
  let after = text runtime in
  let next = get (Batch.observe ~base_path:base) in
  ignore (get (apply base binary specs ids next false));
  (* Existing identities must not append the provider/model definitions again. *)
  Alcotest.check Alcotest.string "idempotent connection definitions" (after ^ "\n# native lane writer fixture\n") (text runtime))
(* With the workspace's running server as the writer (RFC-0482 §3.2), the save
   is decided against the text it holds, staged here and published by
   [commit]; this process writes no file. *)
let test_configure_text_publishes_through_commit () = fixture (fun base runtime binary spec original ->
  fake base binary "pass";
  let specs = [spec "new-a"] in
  let ids = List.map (fun s -> (Runtime_setup_spec.render s).runtime_id) specs in
  let published = ref [] in
  let commit text =
    published := text :: !published;
    Ok server_commit
  in
  let receipt =
    get (Batch.configure_text ~binary ~original_text:original
           ~expected_revision:(Batch.revision_of_text original) ~specs ~runtime_ids:ids
           ~default_runtime_id:(List.hd ids) ~verify:false ~commit ())
  in
  Alcotest.check Alcotest.int "one publication" 1 (List.length !published);
  Alcotest.check Alcotest.bool "the published text keeps the text it started from" true
    (String.starts_with ~prefix:original (List.hd !published));
  Alcotest.check Alcotest.string "this process writes no file" original (text runtime);
  Alcotest.check Alcotest.string "the receipt is the commit's" server_revision
    (Runtime.config_source_revision_to_string receipt.commit.Commit.source_revision);
  match
    Batch.configure_text ~binary ~original_text:(original ^ "\n# written meanwhile\n")
      ~expected_revision:(Batch.revision_of_text original) ~specs ~runtime_ids:ids
      ~default_runtime_id:(List.hd ids) ~verify:false
      ~commit:(fun _ -> Alcotest.fail "a text that moved reached the commit") ()
  with
  | Error Batch.Changed_configuration -> ()
  | Error error -> Alcotest.failf "a text that moved: %s" (Batch.error_message error)
  | Ok _ -> Alcotest.fail "a text that moved since the inventory was saved")
let test_account_model_variants () = fixture (fun base runtime binary _spec _original ->
  fake base binary "pass";
  let spec home model context = Runtime_setup_spec.of_json (`Assoc [
    "choice", `String "codex"; "command", `String "codex";
    "account_home", `String home; "model", `String model;
    "max_context", `Int context; "tools", `Bool true; "streaming", `Bool true])
    |> function Ok spec -> spec | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error) in
  let first = spec "/fixture/account-a" "luna" 272000 in
  let wider = spec "/fixture/account-a" "luna" 500000 in
  let other_model = spec "/fixture/account-a" "astra" 272000 in
  let other_account = spec "/fixture/account-b" "luna" 272000 in
  let specs = [first; wider; other_model; other_account] in
  let ids = List.map (fun spec -> (Runtime_setup_spec.render spec).runtime_id) specs in
  ignore (get (apply base binary specs ids (get (Batch.observe ~base_path:base)) true));
  let read () = match Runtime_toml.parse_file runtime with
    | Ok config -> config | Error _ -> Alcotest.fail "saved account models must parse" in
  let config = read () in
  let provider = Runtime_setup_spec.provider_id first in
  let bindings = List.filter (fun (binding:Runtime_schema.binding) -> binding.provider_id=provider) config.bindings in
  Alcotest.check Alcotest.int "one provider holds both context variants and the other model" 3 (List.length bindings);
  Alcotest.check Alcotest.int "one wizard default for the grouped account" 1
    (List.length (List.filter (fun (binding:Runtime_schema.binding) -> binding.wizard_default) bindings));
  let windows = List.filter_map (fun (binding:Runtime_schema.binding) ->
    let model = List.find (fun (model:Runtime_schema.model_spec) -> model.id=binding.model_id) config.models in
    if model.api_name="luna" then model.max_context else None) bindings |> List.sort Int.compare in
  Alcotest.check (Alcotest.list Alcotest.int) "same API model retains separate context windows" [272000;500000] windows;
  Alcotest.check Alcotest.bool "another account has its own provider" true
    (provider <> Runtime_setup_spec.provider_id other_account);
  let shared_model_key = (Runtime_setup_spec.render first).model_key in
  Alcotest.check Alcotest.string "second account shares the first account's model_key"
    shared_model_key (Runtime_setup_spec.render other_account).model_key;
  Alcotest.check Alcotest.int "two accounts sharing one model emit one [models.<key>] table" 1
    (List.length (List.filter (fun (m : Runtime_schema.model_spec) -> m.id = shared_model_key) config.models));
  let inventory = Runtime_wizard_inventory.to_json config in
  let open Yojson.Safe.Util in
  let row = inventory |> member "integrations" |> to_list
    |> List.find (fun row -> row |> member "id" |> to_string = provider) in
  Alcotest.check Alcotest.int "account inventory offers all three runtime variants" 3
    (row |> member "configured_runtime_ids" |> to_list |> List.length);
  let before = text runtime in
  let next = spec "/fixture/account-a" "luna" 750000 in
  let next_id = (Runtime_setup_spec.render next).runtime_id in
  ignore (get (apply base binary [next] (ids @ [next_id]) (get (Batch.observe ~base_path:base)) true));
  Alcotest.check Alcotest.bool "later additions preserve all existing provider settings" true
    (String.starts_with ~prefix:before (text runtime));
  let after = read () in
  Alcotest.check Alcotest.int "later save keeps exactly one provider for the account" 1
    (List.length (List.filter (fun (row:Runtime_schema.provider) -> row.id=provider) after.providers));
  Alcotest.check Alcotest.int "later save adds a fourth variant under that account" 4
    (List.length (List.filter (fun (binding:Runtime_schema.binding) -> binding.provider_id=provider) after.bindings)))
let test_custom_account_new_model () = fixture (fun base runtime binary spec _original ->
  let configured = {|
[runtime]
default = "operator_account.old"
[providers.operator_account]
protocol = "codex-app-server"
command = "codex"
[models.old]
api-name = "old-model"
max-context = 1024
tools-support = true
[operator_account.old]
wizard-default = true
|} in
  save runtime configured;
  fake base binary "pass";
  let parsed = Runtime_toml.parse_file runtime |> Result.get_ok in
  let raw = spec "new-model" in
  let prepared = Runtime_setup_spec.resolve_provider raw parsed.providers |> Result.get_ok in
  let id = (Runtime_setup_spec.render prepared).runtime_id in
  let receipt = get (apply base binary [raw] [id] (get (Batch.observe ~base_path:base)) true) in
  Alcotest.(check (list string)) "prepared native ID is the committed selection" [id] receipt.runtime_ids;
  let after = Runtime_toml.parse_file runtime |> Result.get_ok in
  Alcotest.(check int) "batch adds a binding without duplicating account" 1 (List.length after.providers);
  Alcotest.(check bool) "operator provider source is retained" true
    (String.starts_with ~prefix:configured (text runtime));
  Alcotest.(check bool) "new binding names the original provider" true
    (List.exists (fun (binding:Runtime_schema.binding) ->
       Runtime_schema.binding_key binding=id && binding.provider_id="operator_account") after.bindings))
(* The account's one runtime is a step's, so there is no table to mark. *)
let test_a_model_joins_an_account_only_an_order_uses () = fixture (fun base runtime binary spec _original ->
  let configured = {|
[providers.operator_account]
protocol = "codex-app-server"
command = "codex"
[runtime]
default = "main"
[runtime.orders.main]
steps = [ { service = "codex", model = "old-model" } ]
[runtime.services.codex.models."old-model"]
max-context = 300000
|} in
  save runtime configured;
  fake base binary "pass";
  let parsed = Runtime_toml.parse_file runtime |> Result.get_ok in
  let raw = spec "added-fallback" in
  let added = Runtime_setup_spec.resolve_provider raw parsed.providers |> Result.get_ok
    |> Runtime_setup_spec.render in
  (match apply base binary [raw] [added.runtime_id] (get (Batch.observe ~base_path:base)) false with
   | Ok _ -> ()
   | Error error ->
     Alcotest.failf "%s%s" (Batch.error_message error)
       (Option.fold ~none:"" ~some:(fun text -> "\n" ^ text) (Batch.error_detail error)));
  match Runtime_toml.parse_file runtime with
  | Ok after -> Alcotest.(check (slist string String.compare)) "the order's runtime stays beside the new one"
      ["operator_account.old-model"; added.runtime_id]
      (List.map Runtime_schema.binding_key after.bindings)
  | Error _ -> Alcotest.fail "the saved file no longer reads")
let test_existing_provider_wizard_default_survives_expansion () =
  List.iter (fun (name, provider_fields, declaration, expected_model, expected_context) ->
    fixture (fun base runtime binary spec _original ->
      let configured = {|
[runtime]
default = "primary.main"
[providers.primary]
protocol = "claude-code"
command = "claude"
[providers.operator_account]
protocol = "codex-app-server"
command = "codex"
|} ^ provider_fields ^ {|
[models.main]
api-name = "primary-model"
max-context = 100000
tools-support = true
[models.old]
api-name = "old-model"
max-context = 1024
tools-support = true
[primary.main]
wizard-default = true
|} ^ declaration in
      save runtime configured;
      fake base binary "pass";
      let parsed = Runtime_toml.parse_file runtime |> Result.get_ok in
      let raw = spec "added-fallback" in
      let prepared = Runtime_setup_spec.resolve_provider raw parsed.providers |> Result.get_ok in
      let added = Runtime_setup_spec.render prepared in
      let selected = ["primary.main"; added.runtime_id] in
      (match apply base binary [raw] selected (get (Batch.observe ~base_path:base)) false with
       | Ok _ -> ()
       | Error error ->
         let detail = Option.fold ~none:"" ~some:(fun text -> "\n" ^ text) (Batch.error_detail error) in
         Alcotest.failf "%s: %s%s" name (Batch.error_message error) detail);
      let after = Runtime_toml.parse_file runtime |> Result.get_ok in
      let provider = List.find (fun (p:Runtime_schema.provider) -> p.id="operator_account") after.providers in
      let chosen = match Runtime_wizard_inventory.binding_for_provider after provider with
        | Ok binding -> binding | Error reason -> Alcotest.fail (name ^ ": " ^ reason) in
      let expected = match expected_model with
        | Some model -> "operator_account." ^ model
        | None -> added.runtime_id in
      Alcotest.(check string) (name ^ ": wizard keeps the prior unambiguous choice")
        expected (Runtime_schema.binding_key chosen);
      Alcotest.(check (option int)) (name ^ ": binding context stays unchanged")
        expected_context chosen.max_context;
      let bindings = List.filter (fun (binding:Runtime_schema.binding) ->
        binding.enabled && binding.provider_id=provider.id) after.bindings in
      Alcotest.(check int) (name ^ ": exactly one enabled wizard default") 1
        (List.length (List.filter (fun (binding:Runtime_schema.binding) -> binding.wizard_default) bindings));
      Alcotest.(check (option string)) (name ^ ": workspace primary remains another provider")
        (Some "primary.main") after.default_runtime_id;
      Alcotest.(check bool) (name ^ ": prior binding comment survives") true
        (List.mem "# retain this binding's operator settings"
          (String.split_on_char '\n' (text runtime)))))
    ["sole implicit", "", "[operator_account.old]\n# retain this binding's operator settings\n", Some "old", None;
     "explicit other model", "", {|
[operator_account.old]
# retain this binding's operator settings
[models.preferred]
api-name = "preferred-model"
max-context = 1024
tools-support = true
[operator_account.preferred]
wizard-default = true
|}, Some "preferred", None;
     "disabled-only prior binding", "", "[operator_account.old]\n# retain this binding's operator settings\nenabled = false\n", None, Some 1024;
     "inline binding", "", "[operator_account]\n# retain this binding's operator settings\nold = { max-context = 8192, price-input = 0.075 }\n", Some "old", Some 8192;
     "dotted binding", "", "[operator_account]\n# retain this binding's operator settings\nold.max-context = 8192\n", Some "old", Some 8192;
     "implicit model set", "model-set = \"single\"\n", "# retain this binding's operator settings\n[model_sets.single]\nmodels = [\"old\"]\n", Some "old", None]

(* Verification calls what the save adds, plus the runtime that becomes the
   first call. A runtime already bound stays unprobed when the chain merely
   contains it, so one exhausted old account cannot block adding another. *)
let test_probes_only_what_changes () = fixture (fun base _runtime binary spec _original ->
  let old_id = (Runtime_setup_spec.render (spec "old-model")).runtime_id in
  let added = spec "added-model" in
  let added_id = (Runtime_setup_spec.render added).runtime_id in
  let probed () = let path = Filename.concat base "verified.jsonl" in
    if not (Sys.file_exists path) then [] else
    text path |> String.split_on_char '\n' |> List.filter (fun line -> line<>"")
    |> List.map (fun line -> Yojson.Safe.from_string line |> Yojson.Safe.Util.to_string) in
  fake base binary "pass";
  let revision = get (Batch.observe ~base_path:base) in
  let receipt = get (apply base binary [added] [old_id; added_id] revision true) in
  Alcotest.check (Alcotest.list Alcotest.string) "unchanged primary is not probed, the addition is" [added_id] (probed ());
  Alcotest.check Alcotest.bool "a save that kept a bound runtime unchecked is not verified" true
    (receipt.readiness = Batch.Partly_checked { limited = []; not_rechecked = [old_id] });
  Alcotest.check Alcotest.string "the receipt names what was not checked again" "partly_checked"
    Yojson.Safe.Util.(Batch.receipt_json receipt |> member "readiness" |> to_string);
  Alcotest.check (Alcotest.list Alcotest.string) "the receipt lists it" [old_id]
    Yojson.Safe.Util.(Batch.receipt_json receipt |> member "not_rechecked" |> to_list |> List.map to_string);
  Sys.remove (Filename.concat base "verified.jsonl");
  let promoted = Runtime_setup_spec.render ~include_provider:false ~wizard_default:false (spec "promoted") in
  let saved = text (Filename.concat (Common.masc_dir_from_base_path ~base_path:base) "config/runtime.toml") in
  save (Filename.concat (Common.masc_dir_from_base_path ~base_path:base) "config/runtime.toml") (saved ^ "\n" ^ promoted.runtime_toml);
  let revision = get (Batch.observe ~base_path:base) in
  let receipt = get (apply base binary [] [promoted.runtime_id; old_id] revision true) in
  Alcotest.check (Alcotest.list Alcotest.string) "an existing runtime promoted to first call is probed alone"
    [promoted.runtime_id] (probed ());
  Alcotest.check Alcotest.bool "the runtime left behind is reported as not checked again" true
    (receipt.readiness = Batch.Partly_checked { limited = []; not_rechecked = [old_id] });
  (* Nothing selected needs a call: no probe runs, and the receipt must not
     read as a verification. *)
  Sys.remove (Filename.concat base "verified.jsonl");
  let revision = get (Batch.observe ~base_path:base) in
  let receipt = get (apply base binary [] [old_id] revision true) in
  Alcotest.check (Alcotest.list Alcotest.string) "reselecting the bound default calls nothing" [] (probed ());
  Alcotest.check Alcotest.bool "reselecting the bound default reports it as not checked again" true
    (receipt.readiness = Batch.Partly_checked { limited = []; not_rechecked = [old_id] }))
let test_cas () = fixture (fun base runtime binary spec original ->
  fake base binary "(base/'.masc/config/runtime.toml').write_text('operator concurrent update')";
  let specs=[spec "new"] in let ids=List.map (fun s -> (Runtime_setup_spec.render s).runtime_id) specs in
  let revision=get (Batch.observe ~base_path:base) in
  Alcotest.check Alcotest.bool "concurrent update refused after validator" true
    (apply base binary specs ids revision false=Error Batch.Changed_configuration);
  Alcotest.check Alcotest.string "concurrent bytes preserved" "operator concurrent update" (text runtime);
  save runtime original)
let test_refusal () = fixture (fun base runtime binary spec original ->
  fake base binary "sys.stderr.write('fixture: stage rejected\\n'); sys.exit(2)";
  let specs=[spec "new"] in let ids=List.map (fun s -> (Runtime_setup_spec.render s).runtime_id) specs in
  let revision=get (Batch.observe ~base_path:base) in
  Alcotest.check Alcotest.bool "native validation failure carries exit and stderr" true
    (apply base binary specs ids revision false
     = Error (Batch.Validation_failed { completion = Process_eio.Child_status (Unix.WEXITED 2); stderr = "fixture: stage rejected\n" }));
  fake base binary "sys.exit(124)";
  Alcotest.check Alcotest.bool "the validator itself returned 124" true
    (apply base binary specs ids revision false
     = Error (Batch.Validation_failed { completion = Process_eio.Child_status (Unix.WEXITED 124); stderr = "" }));
  Alcotest.check Alcotest.string "runtime bytes untouched" original (text runtime))
let unavailable_probe runtime_id ~exit =
  let report = Runtime_verification.Unmeasured
      { runtime_id; code = "runtime_not_configured"; message = "not configured"; detail = None } in
  let stdout = Runtime_verification.report_to_json report |> Yojson.Safe.to_string in
  Printf.sprintf "print(%s); sys.exit(%d)" (Yojson.Safe.to_string (`String stdout)) exit

let test_verification_report () = fixture (fun base _runtime binary spec _original ->
  let specs=[spec "new"] in
  let id=(Runtime_setup_spec.render (spec "new")).runtime_id in
  let revision=get (Batch.observe ~base_path:base) in
  let outcome verify = fake ~verify base binary "pass"; apply base binary specs [id] revision true in
  Alcotest.check Alcotest.bool "failed report carries code, message and detail" true
    (outcome "print(report(a[3],status='failed',failure={'code':'provider_rejected','message':'refused','detail':'HTTP 400 from fixture'})); sys.exit(1)"
     = Error (Batch.Verification_failed { runtime_id = id; code = "provider_rejected"
                                        ; message = "The selected model request failed; check model access, endpoint and authentication."
                                        ; detail = Some "HTTP 400 from fixture" }));
  Alcotest.check Alcotest.bool "unmeasured report carries the command's code" true
    (outcome (unavailable_probe id ~exit:2)
     = Error (Batch.Verification_failed { runtime_id = id; code = "runtime_not_configured"; message = "not configured"; detail = None }));
  let unreadable verify = match outcome verify with
    | Error (Batch.Verification_unreadable { runtime_id; completion = Process_eio.Child_status (Unix.WEXITED 0); stderr = ""; reason = _ }) -> runtime_id = id
    | Ok _
    | Error (Batch.Invalid_selection | Invalid_configuration | Changed_configuration | Configuration_unavailable
            | Model_conflict _ | Child_not_started _ | Validation_failed _ | Commit_refused _ | Verification_failed _
            | Verification_unreadable _ | Write_failed _ | Lock_unavailable | Commit_unobserved _) -> false in
  Alcotest.check Alcotest.bool "verified status with a failure attached is refused" true
    (unreadable "print(report(a[3],failure={'code':'timed_out','message':'late','detail':None}))");
  Alcotest.check Alcotest.bool "a key the writer never writes is refused" true
    (unreadable "d=json.loads(report(a[3])); d['extra']='x'; print(json.dumps(d))");
  Alcotest.check Alcotest.bool "a report naming another runtime is refused" true
    (unreadable "print(report('other.runtime'))"))
let contains text part =
  let n = String.length part in
  let rec at i = i + n <= String.length text && (String.sub text i n = part || at (i + 1)) in
  at 0

let test_contradictory_probe () = fixture (fun base runtime binary spec original ->
  let selected = spec "new" in
  let id = (Runtime_setup_spec.render selected).runtime_id in
  let revision = get (Batch.observe ~base_path:base) in
  let check verify =
    fake ~verify base binary "pass";
    let result = apply base binary [selected] [id] revision true in
    Alcotest.check Alcotest.string "a contradictory verification cannot publish"
      original (text runtime);
    match result with
    | Error (Batch.Verification_unreadable { runtime_id; _ }) ->
      Alcotest.check Alcotest.string "verification names the selected runtime" id runtime_id
    | Ok _ -> Alcotest.fail "a contradictory verification published"
    | Error other -> Alcotest.fail (Batch.error_message other) in
  let limited =
    "print(report(a[3],status='failed',failure={'code':'quota_exhausted','message':'m','detail':'fixture'}),flush=True); " in
  let success patch =
    check ("d=json.loads(report(a[3])); " ^ patch ^ "; print(json.dumps(d))") in
  success "d['model']='different-request'";
  check "print(report(a[3],model='other',status='failed',failure={'code':'quota_exhausted','message':'m','detail':'fixture'})); sys.exit(1)";
  success "d['checks']['response']=False";
  success "d['checks']['tool_called']=False";
  success "d['observed_model']=None";
  success "d['observed_model']='  '";
  check "d=json.loads(report(a[3],status='failed',failure={'code':'quota_exhausted','message':'m','detail':'fixture'})); d['observed_model']='extra'; print(json.dumps(d)); sys.exit(1)";
  check (limited ^ "sys.exit(124)");
  check (limited ^ "sys.exit(0)");
  check (limited ^ "import os,signal; os.kill(os.getpid(),signal.SIGTERM)");
  check "print(report(a[3])); sys.exit(1)";
  check (unavailable_probe id ~exit:1);
  fake ~verify:"print(report(a[3])); (config/'runtime.toml').write_text('changed during probe')" base binary "pass";
  Alcotest.check Alcotest.bool "a changed stage is refused" true
    (apply base binary [selected] [id] revision true = Error Batch.Changed_configuration);
  Alcotest.check Alcotest.string "no unverified bytes were published" original (text runtime))

(* A spent quota or a rate limit is the provider declining for the account's
   usage, not a wrong selection: the runtime is published and named as
   unmeasured while the other selected runtime is still verified. Each code
   starts from the original file, so each pass proves its own publication. A
   different failure later in the same batch still refuses the save and
   publishes nothing. *)
let test_usage_limit_publishes () = fixture (fun base runtime binary spec original ->
  let specs=[spec "verified";spec "limited"] in
  let verified_id, limited_id = match List.map (fun s -> (Runtime_setup_spec.render s).runtime_id) specs with
    | [v; l] -> v, l | _ -> Alcotest.fail "two fixture specs" in
  let limited = Yojson.Safe.to_string (`String limited_id) in
  List.iter (fun code ->
    let verify = Printf.sprintf
      "l=%s; print(report(a[3],status='failed',failure={'code':'%s','message':'m','detail':'fixture %s'}) if a[3]==l else report(a[3])); sys.exit(1 if a[3]==l else 0)"
      limited code code in
    fake ~verify base binary "pass";
    save runtime original;
    let revision=get (Batch.observe ~base_path:base) in
    match apply base binary specs [verified_id; limited_id] revision true with
    | Ok ({ Batch.readiness = Batch.Usage_limited ({ Batch.runtime_id; code = reported }, []); _ } as receipt) ->
      Alcotest.check Alcotest.string (code ^ ": the limited runtime is named") limited_id runtime_id;
      let json = Batch.receipt_json receipt in
      Alcotest.check Alcotest.string (code ^ ": the receipt says usage_limited") "usage_limited"
        Yojson.Safe.Util.(json |> member "readiness" |> to_string);
      Alcotest.check (Alcotest.list (Alcotest.pair Alcotest.string Alcotest.string)) (code ^ ": the receipt lists what was not measured")
        [limited_id, code]
        Yojson.Safe.Util.(json |> member "unverified" |> to_list
          |> List.map (fun row -> (row |> member "runtime_id" |> to_string), (row |> member "code" |> to_string)));
      Alcotest.check Alcotest.string (code ^ ": the report's code is kept") code reported;
      Alcotest.check Alcotest.bool (code ^ ": the limited runtime is published") true
        (contains (text runtime) (Runtime_setup_spec.render ~include_provider:false ~wizard_default:false (spec "limited")).runtime_toml)
    | Ok _ -> Alcotest.fail (code ^ ": the usage limit was not reported")
    | Error error -> Alcotest.fail (code ^ ": " ^ Batch.error_message error))
    ["quota_exhausted"; "rate_limited"];
  let verify = Printf.sprintf
    "l=%s; print(report(a[3],status='failed',failure=({'code':'quota_exhausted','message':'m','detail':'fixture quota'} if a[3]==l else {'code':'provider_rejected','message':'refused','detail':'HTTP 400 from fixture'}))); sys.exit(1)"
    limited in
  fake ~verify base binary "pass";
  (* The passes above published both runtimes; restore the original so this
     case adds them again and both are probed. *)
  save runtime original;
  let before = text runtime in
  let revision=get (Batch.observe ~base_path:base) in
  Alcotest.check Alcotest.bool "a later non-usage failure still refuses the save" true
    (match apply base binary specs [limited_id; verified_id] revision true with
     | Error (Batch.Verification_failed { runtime_id; code = "provider_rejected"; _ }) -> runtime_id = verified_id
     | Ok _ | Error _ -> false);
  Alcotest.check Alcotest.string "a refused save publishes nothing" before (text runtime))
let test_commit_failures () =
  List.iter (fun stage -> fixture (fun base runtime binary spec original ->
    let registry = Runtime.For_testing.snapshot () in
    Fun.protect ~finally:(fun () -> Runtime.For_testing.restore registry) (fun () ->
      fake base binary "pass";
      let added = spec "atomic-account" in
      let id = (Runtime_setup_spec.render added).runtime_id in
      let revision = get (Batch.observe ~base_path:base) in
      let before = Runtime.get_runtimes () in
      let replace_file path mode contents =
        (match stage with Fs_compat.Before_rename -> () | Fs_compat.After_rename ->
          match Fs_compat.write_file_atomic_strict_staged path ~write:(fun out ->
            Unix.fchmod (Unix.descr_of_out_channel out) mode; output_string out contents) with
          | Ok () -> () | Error _ -> Alcotest.fail "fixture rename failed");
        Error {Fs_compat.path;stage;exception_=Sys_error "fixture storage failure";
               backtrace=Printexc.get_callstack 0} in
      let result = Batch.For_testing.configure ~replace_file ~binary ~base_path:base
        ~expected_revision:revision ~specs:[added] ~runtime_ids:[id]
        ~default_runtime_id:id ~verify:false () in
      match stage, result with
      | Fs_compat.Before_rename, Error (Batch.Write_failed _) ->
        Alcotest.check Alcotest.string "prior bytes preserved" original (text runtime);
        Alcotest.check Alcotest.bool "registry unchanged before rename" true
          (before = Runtime.get_runtimes ())
      | Fs_compat.After_rename, Ok receipt ->
        Alcotest.check Alcotest.bool "visible source is retained" true (text runtime <> original);
        Alcotest.check Alcotest.bool "visible account published" true
          (List.exists (fun (runtime:Runtime_instance.t) -> runtime.id=id) (Runtime.get_runtimes ()));
        Alcotest.check Alcotest.string "HTTP and CLI receipt retains uncertainty" "unconfirmed"
          Yojson.Safe.Util.(Batch.receipt_json receipt |> member "commit" |> member "durability" |> to_string);
        Alcotest.check Alcotest.bool "typed receipt retains uncertainty" true
          (match receipt.commit.Commit.durability with Runtime.Durability_unconfirmed _ -> true | Durable -> false)
      | _, Error error -> Alcotest.fail (Batch.error_message error)
      | _, Ok _ -> Alcotest.fail "pre-rename failure reported a commit")))
    [Fs_compat.Before_rename; Fs_compat.After_rename]
let test_lock_release_warning_reaches_receipt () = fixture (fun base runtime binary spec _original ->
  let registry = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore registry) (fun () ->
    fake base binary "pass";
    let added = spec "lock-warning-account" in
    let id = (Runtime_setup_spec.render added).runtime_id in
    let release_failure = { File_lock_eio.lock_path=runtime ^ ".lock";
      phase=File_lock_eio.Release_process_lock;
      cause={File_lock_eio.error=Unix.EIO;operation="private-release-fixture";argument=runtime};
      cleanup_failure=None } in
    let replace_file path mode contents = Fs_compat.write_file_atomic_strict_staged path ~write:(fun out ->
      Unix.fchmod (Unix.descr_of_out_channel out) mode; output_string out contents) in
    let receipt = get (Batch.For_testing.configure ~release_failure ~replace_file ~binary ~base_path:base
      ~expected_revision:(get (Batch.observe ~base_path:base)) ~specs:[added]
      ~runtime_ids:[id] ~default_runtime_id:id ~verify:false ()) in
    Alcotest.check Alcotest.int "completed setup retains its owning lock warning" 1
      (List.length receipt.commit.Commit.lock_warnings);
    Alcotest.check Alcotest.bool "lock uncertainty is distinct from storage durability" true
      (receipt.commit.Commit.durability=Runtime.Durable);
    let json = Batch.receipt_json receipt in
    Alcotest.check Alcotest.string "safe warning code reaches public receipt"
      {|[{"code":"runtime_config_lock_release_unconfirmed"}]|}
      Yojson.Safe.Util.(json |> member "commit" |> member "warnings" |> Yojson.Safe.to_string);
    Alcotest.check Alcotest.bool "private release diagnostic is not published" false
      (contains (Yojson.Safe.to_string json) "private-release-fixture")))

(* The CLI's batch reads the running server's answer to its text save with
   the server's own commit codec: the commit the server wrote comes back
   whole, and one the server never writes is refused. *)
let test_commit_of_answer () =
  let answer commit = Yojson.Safe.to_string (`Assoc [
    "ok",`Bool true;"state",`String "committed";"commit",commit]) in
  (match Batch.commit_of_answer (answer (Commit.to_yojson server_commit)) with
   | Ok commit -> Alcotest.check Alcotest.bool "the server's commit is read back whole" true
       (commit = server_commit)
   | Error detail -> Alcotest.fail detail);
  let extra = `Assoc (("path",`String "/private/runtime.toml") :: server_commit_fields) in
  List.iter (fun (name, body) ->
    Alcotest.check Alcotest.bool name true (Result.is_error (Batch.commit_of_answer body)))
    [ "a commit field the server never writes is refused", answer extra;
      "an answer without a commit is refused", {|{"ok":true}|};
      "a body that is not JSON is refused", "<html>" ]

let test_final_validation_refusal () = fixture (fun base runtime binary spec original ->
  fake base binary "p.write_text('invalid = [')";
  let added = spec "refused-account" in
  let id = (Runtime_setup_spec.render added).runtime_id in
  let revision = get (Batch.observe ~base_path:base) in
  Alcotest.check Alcotest.bool "final validation remains a refusal, not storage failure" true
    (match apply base binary [added] [id] revision false with
     | Error (Batch.Commit_refused _) -> true | Ok _ | Error _ -> false);
  Alcotest.check Alcotest.string "refusal retains original bytes" original (text runtime))
(* 2026-09-15, a MacBook without this repository: the verification child died
   by SIGKILL before its first Claude turn. The summary read "(signal -7; ...)"
   followed by the child's log, and the setup screen dropped the whole sentence
   for its newlines, leaving "Runtime setup did not finish". *)
let test_error_summary_is_one_line () =
  let contains text piece =
    let n = String.length piece and m = String.length text in
    let rec at i = i + n <= m && (String.equal (String.sub text i n) piece || at (i + 1)) in
    at 0 in
  let killed = Batch.Verification_unreadable
    { runtime_id = "setup.runtime"; completion = Process_eio.Child_status (Unix.WSIGNALED Sys.sigkill)
    ; stderr = "[INFO] catalog loaded\n[INFO] bindings loaded\n"
    ; reason = "stdout is not JSON: Blank input data" } in
  let summary = Batch.error_message killed in
  Alcotest.check Alcotest.bool "the summary has no newline" false (String.contains summary '\n');
  Alcotest.check Alcotest.bool "the summary names the signal, not OCaml's number" true
    (contains summary "killed by SIGKILL" && not (contains summary "-7"));
  Alcotest.check Alcotest.bool "the summary leaves the child's log out" false (contains summary "catalog loaded");
  Alcotest.check Alcotest.(option string) "the detail keeps the child's log"
    (Some "[INFO] catalog loaded\n[INFO] bindings loaded") (Batch.error_detail killed);
  let refused = Batch.Validation_failed { completion = Process_eio.Child_status (Unix.WEXITED 3); stderr = " \n" } in
  Alcotest.check Alcotest.string "a validation refusal says how the validator ended"
    "Selected runtime configuration did not pass validation (exit 3)" (Batch.error_message refused);
  Alcotest.check Alcotest.(option string) "a blank stderr is no detail" None (Batch.error_detail refused);
  Alcotest.check Alcotest.(option string) "an error with no child has no detail" None
    (Batch.error_detail Batch.Lock_unavailable)
(* task-2054: the wizard save used to replace the file and stop there, so the
   account it wrote stayed out of the registry the running server serves until
   a restart. The save now commits through the same path as a routing edit,
   and the saved binding must be callable in-process the moment it lands. *)
let test_save_publishes_the_registry () = fixture (fun base _runtime binary spec _original ->
  let registry = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore registry) (fun () ->
    fake base binary "pass";
    let added = spec "registry-account-model" in
    let id = (Runtime_setup_spec.render added).runtime_id in
    let ids runtime = List.map (fun (one : Runtime_instance.t) -> one.Runtime_instance.id) runtime in
    Alcotest.check Alcotest.bool "the account is not callable before the save" false (List.mem id (ids (Runtime.get_runtimes ())));
    let revision = get (Batch.observe ~base_path:base) in
    ignore (get (apply base binary [added] [id] revision false));
    Alcotest.check Alcotest.bool "the saved account is live in the published registry" true (List.mem id (ids (Runtime.get_runtimes ())))))
let test_named_provider_conflicting_accounts_are_refused () = fixture (fun base runtime binary _spec original ->
  fake base binary "pass";
  let provider = Agent_core.Provider_runtime_binding.find "glm-coding" |> Option.get in
  let selection key credential = Runtime_setup_spec.of_json (`Assoc [
    "choice",`String "openai_compatible"; "provider_id",`String "glm-coding";
    "provider_display_name",`String "Coding account"; "provider_declared",`Bool false;
    "model_key",`String key; "model",`String "glm-5.3-flash";
    "max_context",`Int 1000000; "tools",`Bool true; "streaming",`Bool true;
    "supports_image_input",`Bool true; "endpoint",`String provider.base_url;
    "api_key_env",`String credential]) |> Result.get_ok in
  let first = selection "first-model" "FIRST_NAMED_ACCOUNT" in
  let second = selection "second-model" "SECOND_NAMED_ACCOUNT" in
  let specs = [first;second] in
  let ids = List.map (fun spec -> (Runtime_setup_spec.render spec).runtime_id) specs in
  let revision = get (Batch.observe ~base_path:base) in
  (match apply base binary specs ids revision false with
   | Error Batch.Invalid_selection -> ()
   | Error error -> Alcotest.fail (Batch.error_message error)
   | Ok _ -> Alcotest.fail "two account selections were collapsed onto the first provider");
  Alcotest.(check string) "conflicting accounts leave the workspace untouched" original (text runtime);
  Alcotest.(check bool) "rejection precedes child configuration or inference" false
    (Sys.file_exists (Filename.concat base "selected.json")))

let test_named_duplicate_runtime_requires_identical_selection () = fixture (fun base runtime binary _spec original ->
  let previous_key = Sys.getenv_opt "DUPLICATE_NAMED_ACCOUNT" in
  let registry = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () ->
    Runtime.For_testing.restore registry;
    match previous_key with Some key -> Unix.putenv "DUPLICATE_NAMED_ACCOUNT" key
      | None -> Unix.unsetenv "DUPLICATE_NAMED_ACCOUNT") (fun () ->
    Unix.putenv "DUPLICATE_NAMED_ACCOUNT" "fixture-credential";
    fake base binary "pass";
    let provider = Agent_core.Provider_runtime_binding.find "glm-coding" |> Option.get in
    let selection image = Runtime_setup_spec.of_json (`Assoc [
      "choice",`String "openai_compatible"; "provider_id",`String "glm-coding";
      "provider_display_name",`String "Coding account"; "provider_declared",`Bool false;
      "model_key",`String "same-runtime"; "model",`String "glm-5.3-flash";
      "max_context",`Int 1000000; "tools",`Bool true; "streaming",`Bool true;
      "supports_image_input",`Bool image; "endpoint",`String provider.base_url;
      "api_key_env",`String "DUPLICATE_NAMED_ACCOUNT"]) |> Result.get_ok in
    let first = selection true in
    let id = (Runtime_setup_spec.render first).runtime_id in
    let revision = get (Batch.observe ~base_path:base) in
    (match apply base binary [first;selection false] [id] revision false with
     | Error Batch.Invalid_selection -> ()
     | Error error -> Alcotest.fail (Batch.error_message error)
     | Ok _ -> Alcotest.fail "conflicting image declarations were silently deduplicated");
    Alcotest.(check string) "conflicting runtime selections leave configuration unchanged" original (text runtime);
    Alcotest.(check bool) "conflict is refused before staging or inference" false
      (Sys.file_exists (Filename.concat base "selected.json"));
    ignore (get (apply base binary [first;selection true] [id] revision false));
    let parsed = Runtime_toml.parse_file runtime |> Result.get_ok in
    let bindings = List.filter (fun (binding:Runtime_schema.binding) -> binding.provider_id="glm-coding") parsed.bindings in
    Alcotest.(check int) "identical selections produce one binding" 1 (List.length bindings);
    let saved = text runtime in
    let saved_revision = get (Batch.observe ~base_path:base) in
    Sys.remove (Filename.concat base "selected.json");
    (match apply base binary [selection false] [id] saved_revision false with
     | Error Batch.Invalid_selection -> ()
     | Error error -> Alcotest.fail (Batch.error_message error)
     | Ok _ -> Alcotest.fail "a changed named selection was silently replaced by its saved ID");
    Alcotest.(check string) "a saved-ID image conflict leaves the first save untouched" saved (text runtime);
    Alcotest.(check bool) "saved-ID conflict starts no new child configuration" false
      (Sys.file_exists (Filename.concat base "selected.json"));
    ignore (get (apply base binary [] [id] saved_revision false));
    let reused_revision = get (Batch.observe ~base_path:base) in
    ignore (get (apply base binary [selection true] [id] reused_revision false));
    let again = Runtime_toml.parse_file runtime |> Result.get_ok in
    Alcotest.(check int) "identical resubmission reuses the saved binding" 1
      (List.length (List.filter (fun (binding:Runtime_schema.binding) -> binding.provider_id="glm-coding") again.bindings));
    Alcotest.(check bool) "the unverified save does not invoke a model" false
      (Sys.file_exists (Filename.concat base "verified.jsonl"))))

let test_native_selection_checks_saved_binding () =
  fixture (fun base runtime binary _spec _original ->
    fake base binary "pass";
    let selected =
      Runtime_setup_spec.of_json (`Assoc [
        "choice", `String "codex"; "model", `String "alpha";
        "reasoning_effort", `String "high"; "max_context", `Int 8192;
        "tools", `Bool true; "streaming", `Bool true ])
      |> Result.get_ok
    in
    let row = Runtime_setup_spec.render selected in
    let original = "[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String row.runtime_id)
      ^ "\n" ^ row.runtime_toml ^ "\neffort = \"low\"\n" in
    save runtime original;
    let revision = get (Batch.observe ~base_path:base) in
    let answer = apply base binary [selected] [row.runtime_id] revision false in
    Alcotest.(check bool) "the existing ID cannot conceal a different binding effort"
      true (answer = Error Batch.Invalid_selection);
    Alcotest.(check string) "the workspace is unchanged" original (text runtime);
    Alcotest.(check bool) "there was no staging or inference" false
      (Sys.file_exists (Filename.concat base "selected.json")))
;;

let test_edit_across_catalog_publications () =
  fixture (fun _base runtime _binary _spec original ->
    let module Snapshot = Llm_provider.Catalog_snapshot in
    let selected = Snapshot.current () in
    let replacement = Snapshot.of_catalogs ~models:None ~providers:None |> Result.get_ok in
    let edit text =
      Snapshot.publish replacement;
      Snapshot.publish selected;
      "# stale catalog selection\n" ^ text
    in
    let outcome =
      Fun.protect ~finally:(fun () -> Snapshot.publish selected) (fun () ->
        Runtime.edit_config_text ~runtime_config_path:runtime edit)
    in
    Alcotest.(check bool) "a catalog change during an edit refuses the commit"
      true (Result.is_error outcome);
    Alcotest.(check string) "the previous workspace is intact" original (text runtime);
    let accepted =
      Runtime.edit_config_text ~runtime_config_path:runtime (fun text -> "# current selection\n" ^ text)
    in
    Alcotest.(check bool) "a fresh edit can commit the same configuration"
      true (Result.is_ok accepted))
;;

let test_model_conflict_refused () =
  fixture (fun base runtime binary _spec original ->
    fake base binary "pass";
    let account_spec home =
      Runtime_setup_spec.of_json
        (`Assoc
           [ "choice", `String "codex"
           ; "command", `String "codex"
           ; "account_home", `String home
           ; "model", `String "luna"
           ; "max_context", `Int 272000
           ; "tools", `Bool true
           ; "streaming", `Bool true
           ])
      |> Result.get_ok
    in
    let first = account_spec "/fixture/acct-1" in
    let rendered = Runtime_setup_spec.render first in
    let customized =
      original
      ^ "\n[models.\"" ^ rendered.model_key ^ "\"]\n"
      ^ "api-name = \"luna\"\nmax-context = 272000\ntools-support = true\n"
      ^ "streaming = true\ntemperature = 0.2\n"
      ^ "[models.\"" ^ rendered.model_key ^ "\".capabilities]\n"
      ^ "reasoning-streaming-format = \"none\"\n"
    in
    save runtime customized;
    let rev = get (Batch.observe ~base_path:base) in
    (match apply base binary [ first ] [ rendered.runtime_id ] rev false with
     | Error (Batch.Model_conflict key) ->
       Alcotest.(check string) "customized existing model table names conflicting key"
         rendered.model_key key
     | Error error -> Alcotest.fail ("unexpected error: " ^ Batch.error_message error)
     | Ok _ -> Alcotest.fail "customized existing model table must not be reused silently");
    Alcotest.(check string) "customized model conflict leaves file unchanged"
      customized (text runtime);
    (* Same-batch collision: two distinct providers whose named model keys
       expand to the same [models.<key>] with differing declarations must be refused. *)
    save runtime original;
    let glm = Agent_core.Provider_runtime_binding.find "glm" |> Option.get in
    let glm_coding = Agent_core.Provider_runtime_binding.find "glm-coding" |> Option.get in
    let make_named ~provider_id ~(binding : Agent_core.Provider_runtime_binding.t) ~model_key ~image =
      Runtime_setup_spec.of_json
        (`Assoc
           [ "choice", `String "openai_compatible"
           ; "provider_id", `String provider_id
           ; "provider_display_name", `String provider_id
           ; "provider_declared", `Bool false
           ; "model_key", `String model_key
           ; "model", `String "glm-5.3-flash"
           ; "max_context", `Int 1000000
           ; "tools", `Bool true
           ; "streaming", `Bool true
           ; "supports_image_input", `Bool image
           ; "endpoint", `String binding.base_url
           ; "api_key_env", `String "CONFLICT_BATCH_KEY"
           ])
      |> Result.get_ok
    in
    let a = make_named ~provider_id:"glm" ~binding:glm ~model_key:"coding-shared" ~image:true in
    let b = make_named ~provider_id:"glm-coding" ~binding:glm_coding ~model_key:"shared" ~image:false in
    let ids = List.map (fun s -> (Runtime_setup_spec.render s).runtime_id) [ a; b ] in
    let rev2 = get (Batch.observe ~base_path:base) in
    (match apply base binary [ a; b ] ids rev2 false with
     | Error (Batch.Model_conflict key) ->
       Alcotest.(check string) "same-batch colliding model_key refuses with Model_conflict"
         "glm-coding-shared" key
     | Error error -> Alcotest.fail ("unexpected same-batch error: " ^ Batch.error_message error)
     | Ok _ -> Alcotest.fail "same-batch conflicting model_key must not silently misbind"))
;;

let () = Alcotest.run "runtime setup batch" ["workspace",[
  Alcotest.test_case "conflicting model declarations are refused with Model_conflict" `Quick test_model_conflict_refused;
  Alcotest.test_case "client ID retains the requested effort" `Quick test_native_selection_checks_saved_binding;
  Alcotest.test_case "catalog publication during edit keeps the previous text" `Quick test_edit_across_catalog_publications;
  Alcotest.test_case "repeated named runtime IDs require identical selections" `Quick test_named_duplicate_runtime_requires_identical_selection;
  Alcotest.test_case "named provider cannot collapse different credential selections" `Quick test_named_provider_conflicting_accounts_are_refused;
  Alcotest.test_case "extending a provider preserves its wizard choice" `Quick test_existing_provider_wizard_default_survives_expansion;
  Alcotest.test_case "a model joins an account only an order uses" `Quick test_a_model_joins_an_account_only_an_order_uses;
  Alcotest.test_case "native batch reuses custom account" `Quick test_custom_account_new_model;
  Alcotest.test_case "an error summary is one line and names the signal" `Quick test_error_summary_is_one_line;
  Alcotest.test_case "ordered multi-selection and existing bytes" `Quick test_batch;
  Alcotest.test_case "a save through the running server publishes by its commit" `Quick test_configure_text_publishes_through_commit;
  Alcotest.test_case "the saved account is live in the registry without a restart" `Quick test_save_publishes_the_registry;
  Alcotest.test_case "account model variants survive save and inventory" `Quick test_account_model_variants;
  Alcotest.test_case "runtime compare-and-swap" `Quick test_cas;
  Alcotest.test_case "only agreeing child reports authorize publication" `Quick test_contradictory_probe;
  Alcotest.test_case "native refusal publishes nothing" `Quick test_refusal;
  Alcotest.test_case "verification report is read back typed" `Quick test_verification_report;
  Alcotest.test_case "a usage limit publishes the runtime unmeasured" `Quick test_usage_limit_publishes;
  Alcotest.test_case "verification probes only what the save changes" `Quick test_probes_only_what_changes;
  Alcotest.test_case "atomic commit failure preserves visibility and durability" `Quick test_commit_failures;
  Alcotest.test_case "observed lock release warning reaches safe setup receipt" `Quick test_lock_release_warning_reaches_receipt;
  Alcotest.test_case "the server's save answer is read with its commit codec" `Quick test_commit_of_answer;
  Alcotest.test_case "final validation remains a typed refusal" `Quick test_final_validation_refusal]]
