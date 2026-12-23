(** Wake-turn task, trigger, and goal context contracts. *)

open Alcotest

module WO = Masc.Keeper_world_observation
module Prompt = Masc.Keeper_unified_prompt
module Direct_context = Masc.Keeper_direct_turn_context
module Inputs = Masc.Keeper_world_observation_inputs

(* The prompts these tests render ship inside the binary and reach a config
   directory through [Managed_asset_sync], which is the step the server takes
   at boot. Unpacking them once is the whole of this suite's prompt setup.

   What this replaced was two answers to one question: a per-test wrapper that
   pinned the repository's own [config/prompts] and cleared the registry when
   it left, and a suite-wide init that pinned a directory without reading it.
   The wrapper found the repository by climbing up to eight directories from
   the cwd, which a Dune sandbox does not contain, and its clear was global —
   it reached every later test that did not wrap itself, which then read the
   emptied registry as a missing prompt. One source, read once, has neither
   problem. *)
let unpacked_prompt_config =
  lazy
    (let workspace_root = Filename.temp_dir "wake_turn_context_workspace_" "" in
     let config_dir =
       Config_dir_resolver.base_path_config_root ~cwd:workspace_root workspace_root
     in
     Unix.mkdir (Filename.dirname config_dir) 0o700;
     Unix.mkdir config_dir 0o700;
     let prompts_dir = Filename.concat config_dir "prompts" in
     Unix.mkdir prompts_dir 0o700;
     (* [Config_dir_resolver] reports on both children; make the second one so
        a resolution warning does not ride along with every run. *)
     Unix.mkdir (Filename.concat config_dir "keepers") 0o700;
     let sync =
       Masc.Managed_asset_sync.sync
         ~domain:Masc.Managed_asset_sync.Prompts
         ~edit_layer:Masc.Managed_asset_sync.No_edit_layer
         ~read:Embedded_config.read
         ~files:Embedded_config.file_list
         ~dest_dir:prompts_dir
         ()
     in
     (match sync.Masc.Managed_asset_sync.failed with
      | [] -> ()
      | failures ->
          Alcotest.failf "the binary's prompt assets did not unpack: %s"
            (String.concat "; "
               (List.map (fun (rel, msg) -> rel ^ ": " ^ msg) failures)));
     (workspace_root, prompts_dir))

(* Pinning the directory is only half of it. [keeper.workspace] is a slot
   inside [keeper.md] since the fragment files were folded into their group
   files, and slot keys exist only once the directory has been read — pinning
   alone leaves the registry looking for a [keeper.workspace.md] that no
   longer exists, which is what "Prompt 'keeper.workspace' is missing" was.
   [set_markdown_dir] then [Prompt_defaults.init] is the pair
   [Prompt_defaults.bootstrap_runtime] performs at boot. *)
let init_prompt_config_for_tests () =
  let workspace_root, prompts_dir = Lazy.force unpacked_prompt_config in
  Masc_test_deps.adopt_workspace workspace_root;
  Prompt_registry.set_markdown_dir prompts_dir;
  Masc.Prompt_defaults.init ()

let base_observation : WO.world_observation =
  {
    pending_messages = [];
    pending_board_events = [];
    idle_seconds = 0;
    active_goals = Ok [];
    unclaimed_task_count = 0;
    claimable_tasks = [];
    failed_task_count = 0;
    scheduled_automation = WO.empty_scheduled_automation_observation;
    approval_authority =
      { revision = 1; state = WO.Approval_authority_complete; pending = [] };
    backlog_revision = Some 1;
    running_keeper_fiber_count = 0;
    connected_surfaces = [];
    connected_surface_failures = [];
    own_recent_board_posts = [];
    fleet_messages = [];
    own_recent_actions = Ok [];
  }

let meta_of_json json =
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok m -> m
  | Error e -> failwith ("meta_of_json failed: " ^ e)

let meta : Masc.Keeper_meta_contract.keeper_meta =
  meta_of_json
    (`Assoc
      [
        ("name", `String "wake-context-keeper");
        ("trace_id", `String "test-trace-wake-context");
      ])

(* The autonomous trigger section requires a configured default runtime. *)
let runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}

let init_runtime_default_for_tests () =
  let path = Filename.temp_file "wake_turn_context_runtime_" ".toml" in
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc runtime_toml);
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error e -> Alcotest.failf "Runtime.init_default failed: %s" e

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec loop i =
    if i + n > h then false
    else if String.sub haystack i n = needle then true
    else loop (i + 1)
  in
  loop 0

(* Normalize wrapping so assertions match prompt sentences rather than lines. *)
let count_occurrences ~needle haystack =
  let needle_length = String.length needle in
  let haystack_length = String.length haystack in
  let rec loop offset count =
    if needle_length = 0 || offset + needle_length > haystack_length then count
    else if String.sub haystack offset needle_length = needle
    then loop (offset + needle_length) (count + 1)
    else loop (offset + 1) count
  in
  loop 0 0

let make_task ?(handoff_context = None) ~task_status () : Masc_domain.task =
  {
    id = "task-42";
    title = "Wire the wake-turn context";
    description = "test task";
    task_status;
    priority = 3;
    files = [];
    created_at = "2026-07-07T00:00:00Z";
    created_by = None;
    predecessor_task_id = None;
    contract = None;
    handoff_context;
    cycle_count = 0;
    flaw_rejections = [];
    execution_links = Masc_domain.no_execution_links;
  }

let single_task task = Inputs.Current_task { task; other_held_ids = Some [] }

let user_message ?turn_decision ?current_task ?active_goal_summaries
    observation =
  let turn_decision =
    Option.value
      turn_decision
      ~default:(WO.keeper_cycle_decision ~meta observation)
  in
  let current_task =
    match current_task with
    | Some task -> single_task task
    | None -> Inputs.No_current_task
  in
  let { Prompt.world_state = user; _ } =
    Prompt.build_prompt ~origin_channel:None ~turn_decision
      ~current_task ?active_goal_summaries ~observation ()
  in
  user

(* --- Own Recent Actions: arguments ride on refusals --- *)

let action_turn turn_id calls : Masc.Keeper_own_recent_actions.turn =
  { turn_id; calls }
;;

let call ~source_position ~tool ~input ~outcome : Masc.Keeper_own_recent_actions.call =
  { Masc.Keeper_own_recent_actions.tool; input = Masc.Keeper_own_recent_actions.Arguments input; outcome;
    provenance = { task_id=Some "fixture-task"; trace_id=Some "fixture-trace" };
    source_position }
;;

let own_recent_actions_section body =
  let marker = "### Your Recent Actions" in
  match Astring.String.find_sub ~sub:marker body with
  | None -> ""
  | Some start ->
    let rest = String.sub body start (String.length body - start) in
    (match Astring.String.find_sub ~sub:"\n###" rest with
     | None -> rest
     | Some stop -> String.sub rest 0 stop)
;;

(* The live shape that starved keeper [analyst] on 2026-08-23: turns whose
   successful calls carry large argument objects. 1,312 successes carried
   538,743 bytes against 20 refusals carrying 6,417. *)
let test_successful_call_arguments_are_not_replayed () =
  let big = String.make 4000 'x' in
  let observation =
    { base_observation with
      WO.own_recent_actions =
        Ok [ action_turn
            360
            (List.init 20 (fun i ->
               call ~source_position:i
                 ~tool:"keeper_tool_execute"
                 ~input:(Printf.sprintf "{\"i\":%d,\"payload\":\"%s\"}" i big)
                 ~outcome:Masc.Keeper_own_recent_actions.Ok_call))
        ]
    }
  in
  let body = user_message observation in
  let section = own_recent_actions_section body in
  check bool "the calls are still listed, counted in one row" true
    (Option.is_some
       (Astring.String.find_sub ~sub:"[turn 360] keeper_tool_execute ×20 -> ok" section));
  check bool
    (Printf.sprintf "no argument body is replayed (section is %d bytes)"
       (String.length section))
    true
    (Option.is_none (Astring.String.find_sub ~sub:big section))
;;

let test_refused_call_keeps_its_arguments () =
  let payload = "{\"task_id\":\"task-471\",\"note\":\"needs-approval\"}" in
  let observation =
    { base_observation with
      WO.own_recent_actions =
        Ok [ action_turn
            361
            [ call ~source_position:0
                ~tool:"keeper_task_done"
                ~input:payload
                ~outcome:(Masc.Keeper_own_recent_actions.Failed_call (Some "not verified"))
            ]
        ]
    }
  in
  let body = user_message observation in
  let section = own_recent_actions_section body in
  check bool "the refused call keeps what was sent" true
    (Option.is_some (Astring.String.find_sub ~sub:payload section));
  check bool "and says why it was refused" true
    (Option.is_some (Astring.String.find_sub ~sub:"REJECTED: not verified" section))
;;

(* The digest is the salience fix: a keeper re-read the same nonexistent paths
   every autonomous turn on 2026-08-28 while the refusals were already inside
   this window, buried in the row matrix. Five turns of the same rejected
   read must surface as one counted row, ahead of the rows. *)
let test_failure_digest_dedupes_and_counts () =
  let path = "{\"path\":\"/repos/masc/lib/keeper/keeper_sandbox_control.ml\"}" in
  let observation =
    { base_observation with
      WO.own_recent_actions =
        Ok (List.init 5 (fun i ->
            action_turn
              (370 + i)
              [
                call ~source_position:i
                  ~tool:"tool_read_file"
                  ~input:path
                  ~outcome:
                    (Masc.Keeper_own_recent_actions.Failed_call
                       (Some "docker_cat_failed: No such file or directory"));
              ]))
    }
  in
  let body = user_message observation in
  let section = own_recent_actions_section body in
  check bool "digest heading present" true
    (Option.is_some (Astring.String.find_sub ~sub:"Rejected already" section));
  check bool "the same rejected read is counted once" true
    (Option.is_some (Astring.String.find_sub ~sub:" ×5 " section));
  let needle = "docker_cat_failed: No such file or directory" in
  check int "one reason per recorded failure without a second copy in the digest"
    5 (count_occurrences ~needle section);
  let rejected position suffix =
    call ~source_position:position ~tool:"Edit"
      ~input:(String.make 1024 'x' ^ suffix)
      ~outcome:(Masc.Keeper_own_recent_actions.Failed_call (Some ("reason-" ^ suffix)))
  in
  let ambiguous =
    { observation with WO.own_recent_actions =
        Ok [action_turn 375 [rejected 1 "alpha"; rejected 2 "beta"]] }
    |> user_message |> own_recent_actions_section
  in
  List.iter
    (fun suffix ->
      check int "colliding previews keep distinct reasons in the digest"
        2 (count_occurrences ~needle:("reason-" ^ suffix) ambiguous))
    ["alpha"; "beta"];
  let key = Prompt_names.keeper_world_own_recent_actions_turn_rejected_detail_row in
  Fun.protect ~finally:(fun () -> Prompt_registry.clear_prompt_override key) (fun () ->
    match Prompt_registry.set_override key "{{turn_id}} {{tool}} {{input}} {{provenance}}" with
    | Error detail -> fail detail
    | Ok () ->
      let section = own_recent_actions_section (user_message observation) in
      check int "a row override without a reason keeps the latest reason in the digest"
        1 (count_occurrences ~needle section))
;;

(* Successful calls that follow one another with one attribution are one row,
   so the attribution is not stated once per call. A refused call or another
   attribution starts a new row, and no call is dropped: the counts in the rows
   add up to the calls of the turn. *)
let test_successful_calls_with_one_attribution_share_a_row () =
  let module Actions = Masc.Keeper_own_recent_actions in
  let ok tool position =
    call ~source_position:position ~tool ~input:"{}" ~outcome:Actions.Ok_call
  in
  let other_task (c : Actions.call) =
    { c with
      Actions.provenance = { task_id = Some "other-task"; trace_id = Some "fixture-trace" }
    }
  in
  let refused =
    call ~source_position:3 ~tool:"tool_read_file" ~input:"{}"
      ~outcome:(Actions.Failed_call None)
  in
  let observation =
    { base_observation with
      WO.own_recent_actions =
        Ok [ action_turn 77
               [ ok "a" 0; ok "a" 1; ok "b" 2; refused; ok "a" 4; other_task (ok "a" 5) ]
           ]
    }
  in
  let section = own_recent_actions_section (user_message observation) in
  check bool "a run lists its tools in the order called, with counts" true
    (contains ~needle:"[turn 77] a ×2, b -> ok" section);
  check bool "a refused call ends the run and keeps its own row" true
    (contains ~needle:"[turn 77] tool_read_file {} -> REJECTED" section);
  check int "the run after it, and the run of another attribution, are separate rows" 2
    (count_occurrences ~needle:"[turn 77] a -> ok" section);
  check int "each row states its attribution once: four rows for six calls" 4
    (count_occurrences ~needle:"[turn 77] " section)
;;

let test_action_provenance_survives_task_switch () =
  let module Actions = Masc.Keeper_own_recent_actions in
  let row ?task ?trace turn =
    `Assoc (["keeper", `String "me"; "keeper_turn_id", `Int turn;
             "tool", `String "read_file"; "input", `Assoc ["path", `String "file"];
             Masc.Keeper_tool_call_log.input_form_field (`Assoc ["path", `String "file"]);
             "disposition", `String "failed"; "wire_outcome", `String "error";
             "output", `String "unavailable"]
            @ (match task with None -> [] | Some id -> ["task_id", `String id])
            @ (match trace with None -> [] | Some id -> ["trace_id", `String id])) in
  let turns = Actions.turns_of_rows ~keeper_name:"me" ~max_turns:10
      ~window_saturated:false
      [row ~task:"task-A" ~trace:"trace-A" 100;
       row ~task:"task-A" ~trace:"trace-A" 101;
       row ~task:"task-B" ~trace:"trace-B" 1;
       row ~task:"task-A" ~trace:"trace-C" 1;
       row 3; row ~task:"" ~trace:"" 4] in
  check int "same numeric turn in different traces remains distinct" 6 (List.length turns);
  let digests = Actions.digest_failures turns in
  check int "different tasks, traces and unattributed turns do not merge" 5 (List.length digests);
  check (list int) "digest order follows persisted occurrence, not trace-local turn numbers"
    [4;3;1;1;101] (List.map (fun (d : Actions.failure_digest) -> d.failure_last_turn) digests);
  let counts = List.map (fun (d : Actions.failure_digest) -> d.failure_count) digests
    |> List.sort Int.compare in
  check (list int) "only the same recorded task and trace count together" [1;1;1;1;2] counts;
  let task id = { (make_task ~task_status:Masc_domain.Todo ()) with id } in
  let observation = {base_observation with WO.own_recent_actions=Ok turns} in
  let render id = user_message ~current_task:(task id) observation |> own_recent_actions_section in
  let a = render "task-A" and b = render "task-B" in
  let has label text expected = check bool label true
      (Option.is_some (Astring.String.find_sub ~sub:expected text)) in
  has "A was selected before the switch" a
    {|"task_relation":"selected_task","task_id":"task-A","trace_id":"trace-A"|};
  has "old A stays present with its own attribution" b
    {|"task_relation":"other_task","task_id":"task-A","trace_id":"trace-A"|};
  has "B is selected after the switch" b
    {|"task_relation":"selected_task","task_id":"task-B","trace_id":"trace-B"|};
  has "missing and blank attribution remain unknown" b
    {|"task_relation":"unknown_task","task_id":null,"trace_id":null|};
  check int "rendering does not remove previous task history" 6 (List.length turns)
;;

let test_action_occurrences_keep_source_order () =
  let module Actions = Masc.Keeper_own_recent_actions in
  let row ?trace turn tool =
    `Assoc (["keeper", `String "me"; "keeper_turn_id", `Int turn;
      "task_id", `String "task-A"; "tool", `String tool; "input", `Assoc [];
      Masc.Keeper_tool_call_log.input_form_field (`Assoc []);
      "disposition", `String "failed"; "wire_outcome", `String "error"]
      @ (match trace with None -> [] | Some id -> ["trace_id", `String id])) in
  let project ~clipped rows = Actions.turns_of_rows ~keeper_name:"me" ~max_turns:10
      ~window_saturated:clipped rows in
  let unknown_rows = [row 1 "x"; row 1 "x"; row 2 "y"; row 1 "x"] in
  let unknown = project ~clipped:false unknown_rows in
  check (list int) "unknown trace numeric reuse is a new occurrence" [1;2;1]
    (List.map (fun (t : Actions.turn) -> t.turn_id) unknown);
  check (list int) "only contiguous unknown calls count together" [1;1;2]
    (Actions.digest_failures unknown |> List.map (fun (d : Actions.failure_digest) -> d.failure_count));
  let clipped = project ~clipped:true unknown_rows in
  check (list int) "clipping the first unknown occurrence preserves later turn 1" [2;1]
    (List.map (fun (t : Actions.turn) -> t.turn_id) clipped);
  let newest_tools turns = Actions.digest_failures ~limit:2 turns
      |> List.map (fun (d : Actions.failure_digest) -> d.failure_tool) in
  let single_turn = project ~clipped:false
      [row ~trace:"A" 1 "x"; row ~trace:"A" 1 "y"; row ~trace:"A" 1 "z"] in
  check (list string) "same-turn digest selection follows actual call order" ["z";"y"]
    (newest_tools single_turn);
  let interleaved = project ~clipped:false
      [row ~trace:"A" 1 "x"; row ~trace:"B" 1 "y"; row ~trace:"A" 1 "x"] in
  check (list string) "regrouping interleaved turns does not reorder newest refusals" ["x";"y"]
    (newest_tools interleaved);
  let same_trace_interleaved = project ~clipped:false
      [row ~trace:"A" 1 "x"; row ~trace:"A" 2 "x"; row ~trace:"A" 1 "x"] in
  check (list int) "newest source occurrence supplies the digest turn after regrouping" [1]
    (Actions.digest_failures same_trace_interleaved
     |> List.map (fun (d : Actions.failure_digest) -> d.failure_last_turn))
;;

let test_no_digest_without_failures () =
  let observation =
    { base_observation with
      WO.own_recent_actions =
        Ok [ action_turn
            380
            [ call ~source_position:0
                ~tool:"masc_board_list"
                ~input:"{}"
                ~outcome:Masc.Keeper_own_recent_actions.Ok_call ]
        ]
    }
  in
  let body = user_message observation in
  let section = own_recent_actions_section body in
  check bool "no digest heading without refusals" true
    (Option.is_none (Astring.String.find_sub ~sub:"Rejected already" section))
;;

(* An earlier build's rows carry no [input_form]. Their input may carry the
   reserved [_blob] key or be a preview string, so it is not read as
   arguments, and dropping the rows would render their turn with calls
   missing. The calls stay; a refusal says its record does not state the
   form, and shows neither the input nor the refusal text. *)
let test_a_row_without_its_input_form_is_not_read_as_arguments () =
  let module Actions = Masc.Keeper_own_recent_actions in
  let row ~tool ~input outcome =
    `Assoc
      ([ "keeper", `String "me"; "keeper_turn_id", `Int 9
       ; "trace_id", `String "trace-old"; "task_id", `String "task-A"
       ; "tool", `String tool; "input", input ]
       @ outcome)
  in
  let refused input =
    [ "wire_outcome", `String "error"
    ; "output", `String ("Your call to the tool:\n" ^ Yojson.Safe.to_string input) ]
  in
  let reference =
    `Assoc [ "_blob", `Assoc [ "bytes", `Int 1024; "mime", `String "application/json"
                             ; "preview", `String "{}" ] ]
  in
  let arguments = `Assoc [ "path", `String "/old/file.ml" ] in
  let turns =
    Actions.turns_of_rows ~keeper_name:"me" ~max_turns:5 ~window_saturated:false
      [ row ~tool:"masc_board_comment" ~input:reference (refused reference)
      ; row ~tool:"tool_read_file" ~input:arguments (refused arguments)
      ; row ~tool:"masc_board_list" ~input:(`Assoc [])
          [ "disposition", `String "completed"; "wire_outcome", `String "ok" ] ]
  in
  (match turns with
   | [ { Actions.calls; _ } ] ->
     check (list string) "every call stays in its turn"
       [ "masc_board_comment"; "tool_read_file"; "masc_board_list" ]
       (List.map (fun (call : Actions.call) -> call.tool) calls);
     check bool "no call is read as arguments or as a reference" true
       (List.for_all
          (fun (call : Actions.call) ->
             match call.input with
             | Actions.Unstated_input -> true
             | Actions.Arguments _ | Actions.Artifact_reference -> false)
          calls)
   | other -> failf "expected one turn, got %d" (List.length other));
  let section =
    user_message { base_observation with WO.own_recent_actions = Ok turns }
    |> own_recent_actions_section
  in
  check bool "the refusal says its record does not state the form" true
    (contains ~needle:"[turn 9] tool_read_file -> REJECTED (input and reason not shown" section);
  check bool "the digest says the same" true
    (contains ~needle:"tool_read_file ×1 (last turn 9) — input and reason not shown" section);
  check bool "the old input is not shown as arguments" false
    (contains ~needle:"/old/file.ml" section);
  check bool "nor as a stored reference object" false (contains ~needle:{|{"_blob"|} section);
  check bool "a call that landed is still listed" true
    (contains ~needle:"[turn 9] masc_board_list -> ok" section)
;;

(* --- 1. Current Task layer --- *)

let artifact_reader ~base_path =
  let open Masc in
  let schema = Masc.Keeper_runtime_schemas_toml.artifact_read in
  Tool_bridge.agent_core_tool_of_masc_with_execution_env
    ~base_path
    ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Concurrent)
    ~model_projection:(fun () -> Tool_output.bounded_inline_model_projection)
    ~name:schema.name ~description:schema.description ~input_schema:schema.input_schema
    (fun _ args ->
      let execution = Masc.Keeper_artifact_read.handle ~base_path ~args in
      match execution.disposition with
      | Tool_result.Completed () -> Tool_result.make_ok ~tool_name:schema.name
          ~start_time:(Tool_timing.start ()) ?data:execution.data ()
      | Tool_result.Failed class_ -> Tool_result.make_err ~tool_name:schema.name
          ~class_ ~start_time:(Tool_timing.start ()) execution.raw_output
      | Tool_result.Deferred () -> fail "artifact read unexpectedly deferred")
    |> Result.get_ok
;;

let test_failed_payloads_remain_retrievable () =
  let open Masc in
  let module Actions = Masc.Keeper_own_recent_actions in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "action-payloads-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let reader = artifact_reader ~base_path in
  let payload = "{\"patch\":\"" ^ String.make 32000 'x' ^ "\"}" in
  let detail = "Patch rejected: " ^ String.make 16000 'd' in
  let failed = call ~source_position:0 ~tool:"Edit" ~input:payload ~outcome:(Actions.Failed_call (Some detail)) in
  let success = call ~source_position:1 ~tool:"Read" ~input:"unchanged-success" ~outcome:Actions.Ok_call in
  let source = [action_turn 42 [failed; success]; action_turn 43 [{failed with source_position=2}]] in
  let render turns = user_message {base_observation with WO.own_recent_actions=Ok turns} in
  let original = render source in
  let project ~base_path ~tools =
    Actions.externalize_failures ~base_path ~keeper_name:"fixture" ~tools source in
  check string "missing reader keeps the complete briefing" original
    (render (project ~base_path ~tools:[]));
  let projected = project ~base_path ~tools:[reader] in
  let projected_call = match projected with
    | [{Actions.turn_id=42;calls=[call; untouched]}; {turn_id=43;calls=[repeated]}] ->
      check bool "successful call is untouched" true (untouched = success);
      check bool "identical failures retain identical payload references" true
        (call.input = repeated.input && call.outcome = repeated.outcome
         && call.provenance = repeated.provenance);
      check (pair int int) "externalization preserves source occurrence positions" (0, 2)
        (call.source_position, repeated.source_position);
      call
    | _ -> fail "projection changed turn coordinates or call ordering" in
  let reference text = match Tool_output.decode_from_agent_core text with
    | Tool_output.Decoded reference -> reference
    | _ -> fail "failed payload was not externalized" in
  let projected_input = match projected_call.input with
    | Actions.Arguments text -> text
    | Actions.Artifact_reference | Actions.Unstated_input ->
      fail "argument text lost its arguments form" in
  let argument_ref = reference projected_input in
  let detail_ref = match projected_call.outcome with
    | Actions.Failed_call (Some detail) -> reference detail
    | _ -> fail "projection changed the failed outcome" in
  let read_exact (reference : Tool_output.artifact_ref) =
    let rec loop offset parts =
      let execution = Masc.Keeper_artifact_read.handle ~base_path
        ~args:(`Assoc ["sha256", `String reference.sha256; "offset", `Int offset;
          "max_bytes", `Int Masc.Keeper_artifact_read.maximum_max_bytes]) in
      match execution.disposition, execution.data with
      | Tool_result.Completed (), Some json ->
        let open Yojson.Safe.Util in
        let content = json |> member "content" |> to_string in
        let next = json |> member "next_offset" |> to_int in
        let parts = content :: parts in
        if json |> member "eof" |> to_bool then String.concat "" (List.rev parts)
        else if next > offset then loop next parts else fail "artifact read made no progress"
      | _ -> fail "real artifact reader failed" in
    loop 0 [] in
  check string "arguments are retrievable byte for byte" payload (read_exact argument_ref);
  check string "failure detail is retrievable byte for byte" detail (read_exact detail_ref);
  let body = render projected in
  check bool "briefing shrinks without cutting source" true (String.length body < String.length original);
  check bool "call identity and rejected outcome remain visible" true
    (contains ~needle:"[turn 42] Edit" body && contains ~needle:"REJECTED" body);
  check bool "digest and ordinary row both retain the complete argument reference" true
    (count_occurrences ~needle:projected_input body >= 3);
  check int "one complete detail reference per rejection" 2
    (count_occurrences ~needle:detail_ref.sha256 body);
  check string "original source remains unchanged" original (render source);
  let blocked = Filename.concat base_path "blocked-store" in
  Out_channel.with_open_bin blocked (fun channel -> output_string channel "not a directory");
  check string "storage failure keeps the complete briefing" original
    (render (project ~base_path:blocked ~tools:[reader]))
;;

(* #47642: the request history stores an earlier call's arguments as the
   reserved [_blob] reference, and on 2026-11-02 377 calls sent that object as
   their arguments and were refused before execution. Each refusal row replayed
   the object, through the input and again through the refusal text, which
   prints the arguments back, so the next turn copied it once more. The rows go
   through the writer, which keeps only a preview of an oversized input: the
   reserved key beside a large field survives there only as the form the writer
   recorded. *)
let test_refused_artifact_reference_input_is_not_replayed () =
  let open Masc in
  let module Actions = Masc.Keeper_own_recent_actions in
  let module V = Agent_core.Tool_input_validation in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "action-references-" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Fs_compat.remove_tree base_path)
  @@ fun () ->
  Keeper_tool_call_log.init ~base_path ();
  let sha256 = String.make 64 'a' in
  let reference_fields =
    match
      Tool_output.make_artifact_ref ~sha256 ~bytes:1024
        ~preview:{|{"post_id":"p-1","body":"status"}|} ~mime:"application/json"
    with
    | Ok reference ->
      (match Tool_output.normalized_artifact_ref_to_json reference with
       | `Assoc fields -> fields
       | _ -> fail "a normalized reference is an object")
    | Error error -> fail (Tool_output.make_error_to_string error)
  in
  (* After the copied reference: a copy without its digest, the key with a
     value that is not an object, the key beside a field large enough that
     the writer keeps only a preview, and an ordinary refusal. *)
  let calls =
    [ 1, "masc_board_comment", `Assoc reference_fields
    ; 2, "masc_board_comment", `Assoc reference_fields
    ; 2, "Write", `Assoc [ "_blob", `Assoc [ "bytes", `Int 2412; "mime", `String "application/json"
                                          ; "preview", `String {|{"path":"notes.md"}|} ] ]
    ; 3, "keeper_memory_write", `Assoc [ "_blob", `String "stored" ]
    ; 3, "keeper_task_create",
      `Assoc (reference_fields @ [ "content", `String (String.make 5000 'c') ])
    ; 4, "tool_read_file", `Assoc [ "path", `String "/missing/file.ml" ] ]
  in
  List.iter
    (fun (turn, tool, input) ->
       Keeper_tool_call_log.log_call ~keeper_name:"me" ~tool_name:tool ~input
         ~output_text:
           (V.format_errors_inline ~tool_name:tool ~args:input
              [ { V.path = "/post_id"; expected = V.Expected_types [ "string" ]; actual = V.Missing } ])
         ~duration_ms:1.0 ~wire_outcome:Tool_result.Error
         ~trace_id:"trace-A" ~task_id:"task-A" ~keeper_turn_id:turn ())
    calls;
  Keeper_tool_call_log.flush_now ();
  let rows =
    match Keeper_tool_call_log.read_recent ~keeper_name:"me" ~n:50 () with
    | Ok rows -> rows
    | Error (Keeper_tool_call_log.Index_unavailable detail) -> fail detail
  in
  check bool "the writer kept only a preview of the oversized input" true
    (List.exists
       (fun row ->
          Yojson.Safe.Util.member "tool" row = `String "keeper_task_create"
          && (match Yojson.Safe.Util.member "input" row with
              | `String _ -> true
              | _ -> false))
       rows);
  let turns =
    Actions.turns_of_rows ~keeper_name:"me" ~max_turns:10 ~window_saturated:false rows
  in
  let section turns =
    user_message { base_observation with WO.own_recent_actions = Ok turns }
    |> own_recent_actions_section
  in
  let source = section turns in
  let replays_no_reference label section =
    check bool (label ^ ": no stored reference object") false
      (contains ~needle:{|{"_blob"|} section);
    check bool (label ^ ": no reference address") false (contains ~needle:sha256 section)
  in
  replays_no_reference "briefing" source;
  List.iter
    (fun tool ->
       check bool (tool ^ " is still named as refused") true
         (contains ~needle:(tool ^ " -> REJECTED") source))
    [ "masc_board_comment"; "Write"; "keeper_memory_write"; "keeper_task_create" ];
  check int "both reference refusals of one tool are one counted digest row" 1
    (count_occurrences
       ~needle:"masc_board_comment with the reserved `_blob` key in its input ×2 " source);
  check bool "an ordinary refusal still shows what it sent" true
    (contains ~needle:{|tool_read_file {"path":"/missing/file.ml"} -> REJECTED|} source);
  let projected =
    Actions.externalize_failures ~base_path ~keeper_name:"me"
      ~tools:[ artifact_reader ~base_path ] turns
  in
  let reference_calls turns =
    List.concat_map
      (fun (turn : Actions.turn) ->
         List.filter
           (fun (call : Actions.call) ->
              match call.input with
              | Actions.Artifact_reference -> true
              | Actions.Arguments _ | Actions.Unstated_input -> false)
           turn.calls)
      turns
  in
  check int "every reserved-key input is read as a reference" 5
    (List.length (reference_calls turns));
  check bool "the transmission view leaves reference calls as they are" true
    (reference_calls projected = reference_calls turns);
  replays_no_reference "transmission view" (section projected)
;;

let test_current_task_section_renders () =
  let task =
    make_task
      ~task_status:
        (Masc_domain.InProgress
           { assignee = "wake-context-keeper"; started_at = "2026-07-07T01:00:00Z" })
      ~handoff_context:
        (Some
           (Masc_domain.Handoff_decoded {
             summary = "lexer done, parser half-wired";
             reason = None;
             next_step = Some "wire parser to store";
             failure_mode = None;
             evidence_refs = [];
             updated_at = None;
             updated_by = None;
           }))
      ()
  in
  let user = user_message ~current_task:task base_observation in
  check bool "section header" true
    (contains ~needle:"### Current Task (held by you)" user);
  check bool "task id and title" true
    (contains ~needle:"- task-42 — Wire the wake-turn context" user);
  check bool "status line" true
    (contains ~needle:"in progress (wake-context-keeper) since 2026-07-07T01:00:00Z" user);
  (* An unattributed handoff stays explicit when author metadata is absent. *)
  check bool "handoff summary with attribution" true
    (contains
       ~needle:"- Prior handoff (unattributed): lexer done, parser half-wired"
       user);
  check bool "handoff next step" true
    (contains ~needle:"- Suggested next step: wire parser to store" user);
  check bool "no evidence line when the note records no refs" false
    (contains ~needle:"- Handoff evidence:" user)

let test_current_task_section_absent_without_task () =
  let user = user_message base_observation in
  check bool "no section without current task" false
    (contains ~needle:"### Current Task" user)

let task_id_exn value =
  match Keeper_id.Task_id.of_string value with
  | Ok task_id -> task_id
  | Error message -> fail message

let test_current_task_unavailable_is_explicit () =
  (* The needles assert the configured prose — the
     [observation.current_task_unobservable] slot of [keeper.md] — so the
     suite's prompts have to be loaded; without them the renderer falls back
     to different built-in wording. *)
  let task_id = task_id_exn "task-42" in
  let decision = WO.keeper_cycle_decision ~meta base_observation in
  let { Prompt.world_state; _ } =
    Prompt.build_prompt ~origin_channel:None
      ~turn_decision:decision
      ~current_task:
        (Inputs.Current_task_unavailable
           { task_id; error = "primary and recovery backlog decode failed" })
      ~observation:base_observation ()
  in
  check bool "task id remains visible" true
    (contains ~needle:"Task task-42 could not be observed" world_state);
  check bool "storage error is not prompt content" false
    (contains ~needle:"primary and recovery backlog decode failed" world_state)

let test_current_task_missing_is_explicit () =
  let task_id = task_id_exn "task-42" in
  let decision = WO.keeper_cycle_decision ~meta base_observation in
  let { Prompt.world_state; _ } =
    Prompt.build_prompt ~origin_channel:None
      ~turn_decision:decision
      ~current_task:(Inputs.Current_task_missing { task_id; recovery = None })
      ~observation:base_observation ()
  in
  check bool "dangling id remains visible" true
    (contains ~needle:"references task-42" world_state)

let test_recovered_current_task_is_non_authoritative () =
  let recovered_task : Masc_domain.task =
    make_task ~task_status:(Masc_domain.Todo : Masc_domain.task_status) ()
  in
  let decision = WO.keeper_cycle_decision ~meta base_observation in
  let recovery : Masc.Workspace.backlog_recovery =
    { recovery_path = "/tmp/backlog.last-good"; primary_error = "decode failed" }
  in
  let { Prompt.world_state; _ } =
    Prompt.build_prompt ~origin_channel:None
      ~turn_decision:decision
      ~current_task:
        (Inputs.Recovered_current_task { task = recovered_task; recovery })
      ~observation:base_observation ()
  in
  check bool "recovery is not asserted as held authority" false
    (contains ~needle:"Current Task (held by you)" world_state);
  check bool "recovery authority is explicit" true
    (contains
       ~needle:"Current Task (recovery observation; non-authoritative)"
       world_state);
  check bool "primary parser error is not prompt content" false
    (contains ~needle:"decode failed" world_state)


(* One-shot fixtures use the same public preparation product as the real direct
   producer. The request-reprojection scenario below retains one product. *)
let render_direct_context ~current_task
    ~workspace_memory ~workspace_memory_access ~wiki_contents ~lane_updates
    ~approval_authority_text ~recent_direct_conversation_text ~worktree_text
    ~telemetry_feedback_text ~turn_instructions_text =
  let prepared =
    Direct_context.prepare ~direct_input_source:None ~active_goal_summaries:(Ok [])
      ~current_task ~workspace_memory ~wiki_contents ~lane_updates
      ~approval_authority_text ~recent_direct_conversation_text ~worktree_text
      ~telemetry_feedback_text ~turn_instructions_text () in
  Direct_context.project prepared ~workspace_memory_access

let test_other_held_task_ids_follow_primary_ownership () =
  let module W = Masc.Workspace in
  let module D = Masc_domain in
  let root = Masc_test_deps.setup_test_workspace () in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace root) @@ fun () ->
  let config = W.default_config root in
  let _ = W.init config ~agent_name:None in
  let now = "2026-12-01T00:00:00Z" in
  let active assignee = D.InProgress { assignee; started_at = now } in
  let current = make_task ~task_status:(active meta.name) () in
  let meta = { meta with current_task_id = Some (task_id_exn current.id) } in
  let other id task_status =
    { current with id; task_status; title = "unrelated task text" }
  in
  let observe tasks =
    let backlog = W.read_backlog config in
    (match W.write_backlog_result config { backlog with tasks } with
     | Ok _ -> ()
     | Error reason -> fail reason);
    Inputs.read_current_task ~config ~meta
  in
  let claimed = other "task-44" (D.Claimed { assignee = meta.name; claimed_at = now }) in
  let running = other "task-43" (active meta.name) in
  let submitted =
    other "task-45" (D.AwaitingVerification
      { assignee = meta.name; started_at = now; submitted_at = now; verification_id = "v" })
  in
  let others =
    [ claimed; other "task-46" (active "someone-else"); submitted; running
    ; other "task-47" D.Todo
    ; other "task-48" (D.Done { assignee = meta.name; completed_at = now; notes = None })
    ; other "task-49" (D.Cancelled { cancelled_by = meta.name; cancelled_at = now; reason = None })
    ; other "not an id" (active meta.name)
    ]
  in
  let current_task = observe (current :: others) in
  let wake =
    Prompt.build_prompt ~origin_channel:None
      ~turn_decision:(WO.keeper_cycle_decision ~meta base_observation)
      ~current_task ~observation:base_observation ()
  in
  let direct =
    render_direct_context ~current_task ~workspace_memory_access:None
      ~wiki_contents:Masc.Keeper_wiki_contents.Off ~lane_updates:(Ok (`List []))
      ~workspace_memory:Masc.Workspace_memory_ledger.Missing
      ~approval_authority_text:"" ~recent_direct_conversation_text:"" ~worktree_text:""
      ~telemetry_feedback_text:"" ~turn_instructions_text:""
  in
  List.iter (fun body ->
    List.iter (fun needle -> check int needle 1 (count_occurrences ~needle body))
      [ current.id; running.id; claimed.id ];
    List.iter (fun needle -> check bool needle false (contains ~needle body))
      [ running.title; "task-45"; "task-46"; "task-47"; "task-48"; "task-49"; "not an id" ])
    [ wake.world_state; direct ];
  let render = Prompt.format_current_task_observation in
  check (option string) "a backlog reorder leaves the prompt stable"
    (render current_task) (render (observe (List.rev (current :: others))));
  check (option string) "released work leaves no extra context"
    (render (single_task current)) (render (observe [ current; submitted ]));
  let moved = { current with task_status = active "someone-else" } in
  let check_selection task heading =
    let body = Option.value ~default:"" (render (observe [ task; running ])) in
    check bool "the selection is still visible" true (contains ~needle:current.id body);
    check bool "the heading reflects the current hold" true (contains ~needle:heading body);
    check bool "no stale ownership claim" false
      (contains ~needle:"Current Task (held by you)" body);
    check bool "the selection cannot anchor other held IDs" false
      (contains ~needle:running.id body)
  in
  List.iter (fun status ->
    check_selection { current with task_status = status } "Current Task (selection only)")
    [ moved.task_status; D.Claimed { assignee = "someone-else"; claimed_at = now }; D.Todo
    ; D.Done { assignee = meta.name; completed_at = now; notes = None }
    ; D.Cancelled { cancelled_by = meta.name; cancelled_at = now; reason = None } ];
  check_selection { current with task_status = submitted.task_status }
    "Current Task (submitted for verification)";
  let only = Option.value ~default:"" (render (observe [ current ])) in
  check bool "a lone active task is held" true
    (contains ~needle:"Current Task (held by you)" only);
  List.iter (fun tasks ->
    match observe tasks with
    | Inputs.Current_task_unavailable _ -> ()
    | _ -> fail "ambiguous selection exposed a current task")
    [ [ moved; current; running ]; [ current; moved; running ] ];
  let conflict = other running.id (active "someone-else") in
  let alias = other (" " ^ running.id) D.Todo in
  let expected = render (observe [ current; claimed ]) in
  List.iter (fun tasks ->
    check (option string) "only the unambiguous other ID remains"
      expected (render (observe (current :: claimed :: tasks))))
    [ [ running; conflict ]; [ conflict; running ]; [ running; alias ]; [ alias; running ] ]
;;

let test_direct_turn_reuses_current_task_context () =
  let task =
    make_task
      ~task_status:
        (Masc_domain.InProgress
           { assignee = "wake-context-keeper"; started_at = "2026-07-07T01:00:00Z" })
      ~handoff_context:
        (Some
           (Masc_domain.Handoff_decoded {
             summary = "parser is ready for a direct reply";
             reason = None;
             next_step = Some "answer with the current parser status";
             failure_mode = None;
             evidence_refs = [];
             updated_at = None;
             updated_by = None;
           }))
      ()
  in
  let context =
    render_direct_context
      ~workspace_memory_access:None
      ~wiki_contents:Masc.Keeper_wiki_contents.Off
      ~lane_updates:(Ok (`List []))
      ~workspace_memory:Masc.Workspace_memory_ledger.Missing
      ~current_task:(single_task task)
      ~approval_authority_text:"approval authority"
      ~recent_direct_conversation_text:"recent owner message"
      ~worktree_text:"worktree state"
      ~telemetry_feedback_text:"telemetry state"
      ~turn_instructions_text:"turn instructions"
  in
  check int "current task is injected exactly once" 1
    (count_occurrences
       ~needle:"### Current Task (held by you)"
       context);
  check bool "held task id and title" true
    (contains ~needle:"task-42 — Wire the wake-turn context" context);
  check bool "handoff is available to direct reply" true
    (contains ~needle:"parser is ready for a direct reply" context);
  check bool "other fresh direct context is preserved" true
    (contains ~needle:"recent owner message" context);
  check bool "direct reply carries current approval authority" true
    (contains ~needle:"approval authority" context)

let test_direct_turn_has_no_synthetic_task_context () =
  let prepared =
    Direct_context.prepare
      ~direct_input_source:None
      ~active_goal_summaries:(Ok [])
      ~wiki_contents:Masc.Keeper_wiki_contents.Off
      ~lane_updates:(Ok (`List []))
      ~workspace_memory:Masc.Workspace_memory_ledger.Missing
      ~current_task:Inputs.No_current_task
      ~approval_authority_text:""
      ~recent_direct_conversation_text:"recent owner message"
      ~worktree_text:""
      ~telemetry_feedback_text:""
      ~turn_instructions_text:"" ()
  in
  let module Layers = Masc.Keeper_context_layers in
  let partition = Direct_context.project_partition prepared ~workspace_memory_access:None in
  let context = Layers.text partition in
  check bool "no held task means no synthetic task context" false
    (contains ~needle:"### Current Task" context);
  let _goals, remainder = Layers.partition_layer Active_goals partition in
  check string "non-task remainder and its original separator remain exact"
    "\n\nrecent owner message" (Layers.text remainder)

(* Each piece of a direct turn's context is its own span, in the order and
   with the bytes the single span had: every fragment is "\n\n" and its text.
   The [Direct_turn] span keeps the host observations. *)
let test_direct_turn_pieces_keep_their_order_and_bytes () =
  let module Layers = Masc.Keeper_context_layers in
  let current_task =
    single_task
      (make_task
         ~task_status:
           (Masc_domain.InProgress
              { assignee = "wake-context-keeper"; started_at = "2026-07-07T01:00:00Z" })
         ())
  in
  let task_text =
    match Masc.Keeper_unified_prompt.format_current_task_observation current_task with
    | Some text -> text
    | None -> failwith "the held task renders no observation"
  in
  let prepared =
    Direct_context.prepare
      ~direct_input_source:None
      ~active_goal_summaries:(Ok [])
      ~wiki_contents:Masc.Keeper_wiki_contents.Off
      ~lane_updates:(Ok (`List []))
      ~workspace_memory:Masc.Workspace_memory_ledger.Missing
      ~current_task
      ~approval_authority_text:"approval authority"
      ~recent_direct_conversation_text:"recent owner message"
      ~worktree_text:"worktree state"
      ~telemetry_feedback_text:"telemetry state"
      ~turn_instructions_text:"turn instructions" ()
  in
  let partition = Direct_context.project_partition prepared ~workspace_memory_access:None in
  let pieces =
    Layers.sections partition
    |> List.filter_map (fun (section : Layers.section) ->
      match section.section_source with
      | Layers.Unattributed _ -> Some (Layers.source_name section.section_source, section.section_text)
      | Layers.Layer _ -> None)
  in
  check (list (pair string string)) "one span a piece, in order"
    [ "direct_task", "\n\n" ^ task_text
    ; "direct_turn", "\n\napproval authority"
    ; "direct_conversation", "\n\nrecent owner message"
    ; "direct_host_notes", "\n\nworktree state\n\ntelemetry state"
    ; "direct_turn_instructions", "\n\nturn instructions"
    ]
    pieces;
  let _observations, remainder = Layers.partition_layer Active_goals partition in
  check string "the bytes are those of one span"
    ("\n\n" ^ String.concat "\n\n"
       [ task_text; "approval authority"; "recent owner message"; "worktree state"
       ; "telemetry state"; "turn instructions" ])
    (Layers.text remainder)

let shared_reader_access ~offered ~deferred ~loader_alive =
  let tools = List.map (fun name -> Agent_core.Tool.create ~name
    ~description:"fixture tool" ~parameters:[]
    (fun _ -> Ok {Agent_core.Types.content="";content_blocks=None;_meta=None})) offered in
  Masc.Keeper_request_tool_access.create ~offered:tools ~deferred_names:deferred ~loader_alive

let direct_shared_reader () = shared_reader_access
  ~offered:["keeper_workspace_memory_read"] ~deferred:[] ~loader_alive:false

let test_direct_turn_discovers_published_workspace_memory () =
  let module Ledger = Masc.Workspace_memory_ledger in
  let base_path = Filename.temp_dir "direct-workspace-memory" "" in
  let require = function Ok value -> value | Error detail -> fail detail in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Ledger.save ~base_path Ledger.empty |> require;
    let ledger_sha256 = match Ledger.observe ~base_path with
      | Ledger.Available row -> row.ledger_sha256
      | _ -> fail "saved ledger is unavailable" in
    let render () = render_direct_context
      ~workspace_memory_access:(Some (direct_shared_reader ()))
      ~wiki_contents:Masc.Keeper_wiki_contents.Off
      ~lane_updates:(Ok (`List []))
      ~workspace_memory:(Ledger.observe ~base_path)
      ~current_task:Inputs.No_current_task
      ~approval_authority_text:"" ~recent_direct_conversation_text:"owner conversation"
      ~worktree_text:"" ~telemetry_feedback_text:"" ~turn_instructions_text:"" in
    let direct = render () in
    List.iter (fun needle -> check bool "direct reply can inspect shared ledger" true
      (contains ~needle direct))
      [ledger_sha256; "keeper_workspace_memory_read"; "model_classified"; "not_performed";
       "owner conversation"];
    let shared = Prompt.format_workspace_memory_observation ~access:(direct_shared_reader ()) (Ledger.observe ~base_path)
      |> Option.get in
    check bool "direct reply uses the same shared publication renderer" true
      (contains ~needle:shared direct);
    check string "unchanged observation does not accumulate briefing text" direct (render ());
    let target = Filename.concat (Ledger.directory ~base_path) "ledger.json" in
    Sys.remove target;
    let unavailable = render () in
    check bool "missing ledger loses the read target" false
      (contains ~needle:"Current ledger SHA-256" unavailable);
    check bool "unavailable direct reply does not reuse a stale read target" false
      (contains ~needle:ledger_sha256 unavailable))

let test_shared_retrieval_route_follows_actual_request_access () =
  let memory = Masc.Workspace_memory_ledger.Available
    {ledger_sha256="request-ledger";claim_count=1;conflict_count=0;classified_count=1;
     excluded_count=0;building=Ok None;
     briefing=Ok (Masc.Workspace_memory_briefing.Current {source_ids=["c1"];text="UNSELECTED_SHARED_BODY"})} in
  let render offered deferred loader_alive =
    Prompt.format_workspace_memory_observation
      ~access:(shared_reader_access ~offered ~deferred ~loader_alive) memory |> Option.get in
  let direct = render ["keeper_workspace_memory_read"] [] false in
  let discoverable = render ["keeper_tool_search"] ["keeper_workspace_memory_read"] true in
  check bool "direct reader offers selected queries" true (contains ~needle:"{\"query\"" direct);
  check bool "deferred reader requires real discovery route" true
    (contains ~needle:"Use `keeper_tool_search`" discoverable);
  List.iter (fun text ->
    check bool "unreachable reader is not a read command" false
      (contains ~needle:"use `keeper_workspace_memory_read`" text))
    [render [] ["keeper_workspace_memory_read"] true;
     render ["keeper_tool_search"] [] true;
     render ["keeper_tool_search"] ["keeper_workspace_memory_read"] false];
  List.iter (fun text -> check bool "capability projection does not inject broad memory" false
    (contains ~needle:"UNSELECTED_SHARED_BODY" text)) [direct;discoverable;render [] [] false]

let test_workspace_memory_observation_distinguishes_briefing_states () =
  let module Ledger = Masc.Workspace_memory_ledger in
  let module Briefing = Masc.Workspace_memory_briefing in
  let text = "Board claims require checking the original source before acting." in
  let summary : Briefing.summary = { source_ids = ["c1"]; text } in
  let render briefing =
    Prompt.format_workspace_memory_observation ~access:(direct_shared_reader ())
      (Ledger.Available
         { ledger_sha256 = "briefing-sha"; claim_count = 1; conflict_count = 0;
           classified_count = 1; excluded_count = 0; building = Ok None; briefing })
    |> Option.get in
  let current = render (Ok (Briefing.Current summary)) in
  check bool "current briefing body waits for explicit retrieval" false (contains ~needle:text current);
  check bool "turn can search for its own task" true (contains ~needle:"\"query\"" current);
  let stale = render (Ok (Briefing.Stale summary)) in
  check bool "stale briefing body is not unsolicited context" false (contains ~needle:text stale);
  let pending = render (Ok Briefing.Missing) in
  let unavailable = render (Error "briefing storage read failed") in
  (* Each briefing state has its own rendering, whatever its words are: a
     stale summary shown as current would make two of these equal. *)
  let states =
    [ "current", current; "stale", stale; "missing", pending; "unreadable", unavailable ]
  in
  List.iteri (fun left_index (left_name, left) ->
    List.iteri (fun right_index (right_name, right) ->
      if left_index < right_index then
        check bool
          (Printf.sprintf "%s and %s briefings render differently" left_name right_name)
          false
          (String.equal left right)) states) states;
  List.iter (fun rendered ->
    check bool "missing or unreadable summaries do not invent text" false
      (contains ~needle:text rendered);
    check bool "readable ledger remains available without a briefing" true
      (contains ~needle:"briefing-sha" rendered
       && contains ~needle:"keeper_workspace_memory_read" rendered)) [pending; unavailable]

(* These check what reaches the
   request and which route was chosen, not the wording: the route is compared
   against whatever the named prompt renders today. *)
let wiki_reader ~offered ~deferred ~loader_alive =
  shared_reader_access ~offered ~deferred ~loader_alive

let direct_wiki_reader () =
  wiki_reader ~offered:["keeper_wiki_read"] ~deferred:[] ~loader_alive:false

let prompt_fragment name =
  match Prompt_registry.render_prompt_template name [] with
  | Ok text -> text
  | Error detail -> fail detail

let one_wiki_page =
  Masc.Keeper_wiki_contents.Listed
    [ Masc.Wiki_journal.Page
        { file = "pm-setlist.md"; title = "Setlist"; summary = "Usual song order" } ]

let test_wiki_contents_come_from_the_pages_not_index_md () =
  let module Wiki = Masc.Tool_wiki in
  let base_path = Filename.temp_dir "keeper-wiki-toc" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let ctx = { Wiki.base_path; agent_name = "wiki-fixture" } in
    List.iter (fun page ->
      ignore (Wiki.dispatch ctx ~name:"masc_wiki_create"
        ~args:(`Assoc [ "page", `String page; "title", `String (page ^ " title");
                        "summary", `String (page ^ " summary"); "source", `String "research";
                        "body", `String "PAGE_BODY_STAYS_OUT" ]));
      check bool ("fixture page written: " ^ page) true
        (Sys.file_exists (Wiki.page_path ~base_path page)))
      ["pm-setlist"; "rfc-map"];
    let wiki_root = Wiki.wiki_root ~base_path in
    (* The live wiki on 2026-10-14: index.md named one page of eleven. *)
    Out_channel.with_open_text (Filename.concat wiki_root Masc.Wiki_journal.index_file)
      (fun oc -> Out_channel.output_string oc
         (Masc.Wiki_journal.render_index
            [ Masc.Wiki_journal.Page
                { file = "rfc-map.md"; title = "rfc-map title"; summary = "rfc-map summary" } ]));
    Out_channel.with_open_text (Filename.concat wiki_root "broken.md")
      (fun oc -> Out_channel.output_string oc "no frontmatter\n");
    let wiki_contents = Masc.Keeper_wiki_contents.observe ~base_path in
    let entries = match wiki_contents with
      | Masc.Keeper_wiki_contents.Listed entries -> entries
      | Unlisted detail -> fail detail
      | Off -> fail "the wiki contents switch is on by default" in
    check int "one entry per file, broken file included" 3 (List.length entries);
    let direct = render_direct_context
      ~workspace_memory_access:(Some (direct_wiki_reader ()))
      ~wiki_contents
      ~lane_updates:(Ok (`List []))
      ~workspace_memory:Masc.Workspace_memory_ledger.Missing
      ~current_task:Inputs.No_current_task
      ~approval_authority_text:"" ~recent_direct_conversation_text:"owner conversation"
      ~worktree_text:"" ~telemetry_feedback_text:"" ~turn_instructions_text:"" in
    let paragraph =
      Prompt.format_wiki_observation ~access:(direct_wiki_reader ()) wiki_contents |> Option.get in
    check bool "direct reply uses the same wiki renderer" true (contains ~needle:paragraph direct);
    check bool "page count is reported" true
      (contains ~needle:(Printf.sprintf "Wiki files: %d." (List.length entries)) direct);
    check bool "volatile wiki titles stay out of prompt prefix" false
      (contains ~needle:"pm-setlist.md" direct);
    check bool "page bodies stay out" false (contains ~needle:"PAGE_BODY_STAYS_OUT" direct))

let test_wiki_route_follows_actual_request_access () =
  let routes =
    [ Prompt_names.keeper_context_wiki_retrieval_direct;
      Prompt_names.keeper_context_wiki_retrieval_discoverable;
      Prompt_names.keeper_context_wiki_retrieval_unavailable;
      Prompt_names.keeper_context_wiki_retrieval_preview ] in
  let expect label expected rendered =
    List.iter (fun name ->
      check bool (label ^ " renders only " ^ expected ^ ": " ^ name)
        (String.equal name expected) (contains ~needle:(prompt_fragment name) rendered))
      routes in
  let render ?access () = Prompt.format_wiki_observation ?access one_wiki_page |> Option.get in
  expect "direct" Prompt_names.keeper_context_wiki_retrieval_direct
    (render ~access:(direct_wiki_reader ()) ());
  expect "discoverable" Prompt_names.keeper_context_wiki_retrieval_discoverable
    (render ~access:(wiki_reader ~offered:["keeper_tool_search"] ~deferred:["keeper_wiki_read"]
                       ~loader_alive:true) ());
  List.iter (fun access ->
    expect "unreachable" Prompt_names.keeper_context_wiki_retrieval_unavailable
      (render ~access ()))
    [ wiki_reader ~offered:[] ~deferred:["keeper_wiki_read"] ~loader_alive:true;
      wiki_reader ~offered:["keeper_tool_search"] ~deferred:[] ~loader_alive:true;
      wiki_reader ~offered:["keeper_tool_search"] ~deferred:["keeper_wiki_read"]
        ~loader_alive:false ];
  expect "preview" Prompt_names.keeper_context_wiki_retrieval_preview (render ())

let test_wiki_paragraph_needs_pages_and_hides_listing_errors () =
  check (option string) "no page, no paragraph" None
    (Prompt.format_wiki_observation ~access:(direct_wiki_reader ())
       (Masc.Keeper_wiki_contents.Listed []));
  check (option string) "switched off, no paragraph" None
    (Prompt.format_wiki_observation ~access:(direct_wiki_reader ()) Masc.Keeper_wiki_contents.Off);
  let detail = "WIKI_LISTING_IO_DETAIL" in
  let failed =
    Prompt.format_wiki_observation ~access:(direct_wiki_reader ())
      (Masc.Keeper_wiki_contents.Unlisted detail) |> Option.get in
  check bool "a listing failure renders the unavailable prompt" true
    (contains ~needle:(prompt_fragment Prompt_names.keeper_context_wiki_unavailable) failed);
  check bool "the IO detail stays out of the model context" false (contains ~needle:detail failed)

(* Checks the prompt builder, not the turn that calls it: [?wiki_contents]
   defaults to [Off], so a turn that stopped passing it would still compile. *)
let test_build_prompt_carries_the_wiki_layer () =
  let decision = WO.keeper_cycle_decision ~meta base_observation in
  let access = direct_wiki_reader () in
  let wiki_layer_bytes ?wiki_contents () =
    let { Prompt.world_partition; world_state; _ } =
      Prompt.build_prompt ~origin_channel:None ~turn_decision:decision ~current_task:Inputs.No_current_task
        ~workspace_memory_access:access ?wiki_contents ~observation:base_observation () in
    let bytes =
      Masc.Keeper_context_layers.receipt_to_json world_partition
      |> Yojson.Safe.Util.member "spans" |> Yojson.Safe.Util.to_list
      |> List.filter_map (fun span ->
        let open Yojson.Safe.Util in
        match span |> member "source" |> member "layer" with
        | `String "wiki" -> Some (span |> member "bytes" |> to_int)
        | _ -> None) in
    world_state, bytes in
  let paragraph = Prompt.format_wiki_observation ~access one_wiki_page |> Option.get in
  let world_state, bytes = wiki_layer_bytes ~wiki_contents:one_wiki_page () in
  check bool "the wiki paragraph reaches the autonomous turn" true
    (contains ~needle:paragraph world_state);
  check (list int) "the context receipt counts the wiki layer" [String.length paragraph] bytes;
  let _, absent = wiki_layer_bytes () in
  check (list int) "no wiki contents, no wiki layer" [] absent

let test_shared_storage_route_follows_actual_request_access () =
  let routes =
    [ Prompt_names.keeper_context_shared_storage_retrieval_direct;
      Prompt_names.keeper_context_shared_storage_retrieval_discoverable;
      Prompt_names.keeper_context_shared_storage_retrieval_preview ] in
  let expect label expected rendered =
    List.iter (fun name ->
      check bool (label ^ " renders only " ^ expected ^ ": " ^ name)
        (String.equal name expected) (contains ~needle:(prompt_fragment name) rendered))
      routes in
  let sample =
    Ok [ "r2-assets", Masc.Keeper_storage.Read_write
       ; "icloud", Masc.Keeper_storage.Read ] in
  let render ?access () =
    Prompt.format_shared_storage_observation ?access sample |> Option.get in
  let direct_access =
    shared_reader_access ~offered:["keeper_artifact_transfer"] ~deferred:[] ~loader_alive:false in
  let direct_text = render ~access:direct_access () in
  expect "direct" Prompt_names.keeper_context_shared_storage_retrieval_direct direct_text;
  check bool "storages render deterministically sorted with access mode" true
    (contains ~needle:"- icloud (read)\n- r2-assets (read_write)" direct_text);
  let discoverable_access =
    shared_reader_access ~offered:["keeper_tool_search"]
      ~deferred:["keeper_artifact_transfer"] ~loader_alive:true in
  expect "discoverable" Prompt_names.keeper_context_shared_storage_retrieval_discoverable
    (render ~access:discoverable_access ());
  List.iter (fun access ->
    check (option string) "denied or unreachable transfer tool emits zero bytes" None
      (Prompt.format_shared_storage_observation ~access sample))
    [ shared_reader_access ~offered:[] ~deferred:["keeper_artifact_transfer"] ~loader_alive:true;
      shared_reader_access ~offered:["keeper_tool_search"] ~deferred:[] ~loader_alive:true;
      shared_reader_access ~offered:["keeper_tool_search"]
        ~deferred:["keeper_artifact_transfer"] ~loader_alive:false ];
  expect "preview" Prompt_names.keeper_context_shared_storage_retrieval_preview (render ())

let test_shared_storage_absent_when_empty_or_error () =
  let direct_access =
    shared_reader_access ~offered:["keeper_artifact_transfer"] ~deferred:[] ~loader_alive:false in
  check (option string) "zero assigned storages emits zero bytes" None
    (Prompt.format_shared_storage_observation ~access:direct_access (Ok []));
  check (option string) "registry error emits zero bytes" None
    (Prompt.format_shared_storage_observation ~access:direct_access
       (Error Masc.Keeper_storage.Registry_unavailable))

let test_shared_storage_reaches_direct_and_autonomous_turns_live () =
  Eio_main.run @@ fun env ->
  let prev_fs = Fs_compat.get_fs_opt () in
  let base_path = Unix.realpath (Filename.temp_dir "keeper-shared-storage-turn-" "") in
  Fun.protect
    ~finally:(fun () ->
      (match prev_fs with
       | Some fs -> Fs_compat.set_fs fs
       | None -> Fs_compat.clear_fs ());
      Fs_compat.remove_tree base_path)
  @@ fun () ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Masc.Workspace.default_config base_path in
  Fs_compat.mkdir_p (Masc.Workspace.masc_dir config);
  let secret_host_dir = Filename.concat base_path "operator-private-host-folder" in
  Unix.mkdir secret_host_dir 0o700;
  let alice_uid = Keeper_id.Uid.generate () in
  let bob_uid = Keeper_id.Uid.generate () in
  let alice_name = Result.get_ok (Keeper_id.Keeper_name.of_string "alice") in
  Result.get_ok
    (Masc.Keeper_storage.set ~base_path ~name:"studio" ~path:secret_host_dir
       ~grants:[ Masc.Keeper_storage.{ keeper = alice_name; uid = alice_uid; access = Masc.Keeper_storage.Read_write } ]);
  let alice_inputs =
    Masc.Keeper_turn_shared_inputs.observe ~config ~keeper_name:"alice"
      ~keeper_uid:alice_uid () in
  let bob_inputs =
    Masc.Keeper_turn_shared_inputs.observe ~config ~keeper_name:"bob"
      ~keeper_uid:bob_uid () in
  let anon_inputs =
    Masc.Keeper_turn_shared_inputs.observe ~config ~keeper_name:"alice" () in
  check bool "bob has no assigned storages" true (bob_inputs.shared_storage = Ok []);
  check bool "missing uid observes no storages" true (anon_inputs.shared_storage = Ok []);
  let discoverable =
    shared_reader_access ~offered:["keeper_tool_search"]
      ~deferred:["keeper_artifact_transfer"] ~loader_alive:true in
  let direct_prepared =
    Direct_context.prepare ~direct_input_source:None ~active_goal_summaries:(Ok [])
      ~current_task:Inputs.No_current_task
      ~workspace_memory:Masc.Workspace_memory_ledger.Missing
      ~wiki_contents:Masc.Keeper_wiki_contents.Off
      ~shared_storage:alice_inputs.shared_storage
      ~lane_updates:(Ok (`List []))
      ~approval_authority_text:"" ~recent_direct_conversation_text:"owner msg"
      ~worktree_text:"" ~telemetry_feedback_text:"" ~turn_instructions_text:"" () in
  let direct_partition =
    Direct_context.project_partition direct_prepared ~workspace_memory_access:(Some discoverable) in
  let direct_text = Masc.Keeper_context_layers.text direct_partition in
  check bool "direct turn includes assigned storage name and access" true
    (contains ~needle:"- studio (read_write)" direct_text);
  check bool "direct turn instructs keeper_artifact_transfer discovery" true
    (contains ~needle:"keeper_artifact_transfer" direct_text);
  check bool "direct turn never leaks host path" false
    (contains ~needle:"operator-private-host-folder" direct_text);
  check bool "direct turn attributes Shared_storage as a typed layer" true
    (Masc.Keeper_context_layers.contains_source
       (Masc.Keeper_context_layers.Layer Masc.Keeper_context_layers.Shared_storage)
       direct_partition);
  let decision = WO.keeper_cycle_decision ~meta base_observation in
  let auto_parts =
    Prompt.build_prompt ~origin_channel:None ~turn_decision:decision
      ~current_task:Inputs.No_current_task
      ~workspace_memory_access:discoverable
      ~shared_storage:alice_inputs.shared_storage
      ~observation:base_observation () in
  check bool "autonomous turn includes assigned storage" true
    (contains ~needle:"- studio (read_write)" auto_parts.world_state);
  check bool "autonomous turn never leaks host path" false
    (contains ~needle:"operator-private-host-folder" auto_parts.world_state);
  check bool "autonomous turn attributes Shared_storage layer" true
    (Masc.Keeper_context_layers.contains_source
       (Masc.Keeper_context_layers.Layer Masc.Keeper_context_layers.Shared_storage)
       auto_parts.world_partition);
  (* Revoking the grant removes the storage immediately on the next observation. *)
  Result.get_ok
    (Masc.Keeper_storage.set ~base_path ~name:"studio" ~path:secret_host_dir ~grants:[]);
  let after_revoke =
    Masc.Keeper_turn_shared_inputs.observe ~config ~keeper_name:"alice"
      ~keeper_uid:alice_uid () in
  let auto_after =
    Prompt.build_prompt ~origin_channel:None ~turn_decision:decision
      ~current_task:Inputs.No_current_task
      ~workspace_memory_access:discoverable
      ~shared_storage:after_revoke.shared_storage
      ~observation:base_observation () in
  check bool "revoked grant removes Shared_storage layer on next turn" false
    (Masc.Keeper_context_layers.contains_source
       (Masc.Keeper_context_layers.Layer Masc.Keeper_context_layers.Shared_storage)
       auto_after.world_partition)

let test_open_goal_store_keeps_one_stable_safety_contract () =
  let meta_with_goal =
    meta_of_json
      (`Assoc
        [
          ("name", `String "wake-context-keeper");
          ("trace_id", `String "test-trace-wake-context");
        ])
  in
  let config = Masc.Workspace.default_config "/tmp/unused" in
  let base_system_prompt =
    match
      Masc.Keeper_run_context.build_base_system_prompt
        ~config
        ~profile_defaults:
          Masc.Keeper_types_profile_defaults.empty_keeper_profile_defaults
        ~meta:meta_with_goal
    with
    | Ok (_, prompt) -> prompt
    | Error error -> fail (Masc.Keeper_run_context.base_prompt_error_to_string error)
  in
  check bool "removed per-Keeper goal id is absent" false
    (contains ~needle:"- missing-goal\n" base_system_prompt);
  check bool "identity block is preserved" true
    (contains ~needle:"<identity>" base_system_prompt);
  (* Direct and autonomous turns both send this one prompt. *)
  check bool "shared system block is preserved" true
    (contains ~needle:"<system>" base_system_prompt)

(* --- 2. Threaded turn decision --- *)

let test_threaded_stimulus_decision_renders_wake_reason () =
  (* A bootstrap event-queue stimulus on an otherwise empty world: the real
     scheduler decision knows the trigger; a local recompute cannot. *)
  let decision =
    WO.keeper_cycle_decision
      ~event_queue_triggers:[ WO.Bootstrap_stimulus ]
      ~meta base_observation
  in
  check bool "fixture: stimulus decision runs" true decision.WO.should_run;
  let threaded = user_message ~turn_decision:decision base_observation in
  check bool "wake-reason section present" true
    (contains ~needle:"### Autonomous Trigger" threaded);
  check bool "reactive scheduler line" true
    (contains ~needle:"- Scheduler: reactive turn (external stimulus)." threaded);
  check bool "bootstrap reason listed" true
    (contains ~needle:"bootstrap" threaded)

(* #57328: a turn the scheduler runs did not start from a channel message, so
   its final text reaches no channel. Its input message closes with a
   [Reply delivery] block that says so, and when the wake carries the channel
   the work came from, it names that channel and, for a connector
   keeper_surface_post reaches, the surface that posts there. The block sits
   where a connector turn's [Reply delivery] sits, at the message, not in the
   world frame. *)
let test_woken_turn_hears_where_its_text_goes () =
  let decision =
    WO.keeper_cycle_decision
      ~event_queue_triggers:[ WO.Bootstrap_stimulus ]
      ~meta base_observation
  in
  let prompt_from origin_channel =
    Prompt.build_prompt ~origin_channel ~turn_decision:decision
      ~current_task:Inputs.No_current_task ~observation:base_observation ()
  in
  let prompt channel =
    prompt_from
      (Option.map (fun channel -> Masc.Keeper_wake_reply_delivery.Takes_posts channel) channel)
  in
  let render name vars =
    match Prompt_registry.render_prompt_template name vars with
    | Ok text -> text
    | Error detail -> fail detail
  in
  let closes_with block (built : Prompt.turn_prompt_parts) =
    String.ends_with ~suffix:("\n\n" ^ block) built.user_message
    && not (contains ~needle:block built.world_state)
  in
  let operator_view = render Prompt_names.keeper_context_wake_reply_delivery_operator_view [] in
  check bool "without a channel the message closes with: the text stays in the operator view"
    true (closes_with operator_view (prompt None));
  let discord =
    match
      Keeper_continuation_channel.discord ~guild_id:(Some "guild-1") ~channel_id:"channel-1"
        ~parent_channel_id:None ~thread_id:None ~reply_to_message_id:"message-1"
        ~user_id:"user-1" ()
    with
    | Ok channel -> channel
    | Error detail -> fail detail
  in
  check bool "a Discord origin is named with the surface that posts there" true
    (closes_with
       (render Prompt_names.keeper_context_wake_reply_delivery_posts_to_origin
          [ "origin", Keeper_continuation_channel.describe discord; "surface", "discord" ]
        ^ "\n\n"
        ^ render Prompt_names.keeper_context_discord_drawing [])
       (prompt (Some discord)));
  check bool "a Discord origin hears no Slack drawing" false
    (contains ~needle:"[Slack drawing]" (prompt (Some discord)).user_message);
  let slack =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some "T1")
        ~channel_id:"D1" ~thread_ts:(Some "1797487688.272749") ~user_id:"U1"
    with
    | Ok channel -> channel
    | Error detail -> fail detail
  in
  check bool "a Slack origin is named, then hears what Slack draws" true
    (closes_with
       (render Prompt_names.keeper_context_wake_reply_delivery_posts_to_origin
          [ "origin", Keeper_continuation_channel.describe slack; "surface", "slack" ]
        ^ "\n\n"
        ^ render Prompt_names.keeper_context_wake_slack_drawing [])
       (prompt (Some slack)));
  check bool "a Slack origin that takes no posts is named and no more" true
    (closes_with
       (render Prompt_names.keeper_context_wake_reply_delivery_names_origin
          [ "origin", Keeper_continuation_channel.describe slack ])
       (prompt_from (Some (Masc.Keeper_wake_reply_delivery.Takes_no_posts slack))));
  check bool "wake drawing omits final text channel guidance" false
    (contains ~needle:"final text" (render Prompt_names.keeper_context_wake_slack_drawing []));
  check bool "wake drawing makes the skill optional" true
    (contains ~needle:"If you have keeper_skill" (render Prompt_names.keeper_context_wake_slack_drawing []));
  let keeper_route =
    match Keeper_continuation_channel.keeper ~keeper_name:"asking-keeper" with
    | Ok channel -> channel
    | Error detail -> fail detail
  in
  let keeper_prompt = prompt (Some keeper_route) in
  check bool "a Keeper origin is named" true
    (closes_with
       (render Prompt_names.keeper_context_wake_reply_delivery_names_origin
          [ "origin", Keeper_continuation_channel.describe keeper_route ])
       keeper_prompt);
  check bool "a Keeper origin names no post surface" false
    (contains ~needle:"keeper_surface_post with surface" keeper_prompt.user_message)

let test_bootstrap_stimulus_keeps_reactive_channel () =
  let decision =
    WO.keeper_cycle_decision
      ~event_queue_triggers:[ WO.Bootstrap_stimulus ]
      ~meta
      base_observation
  in
  match decision.WO.channel with
  | WO.Reactive -> ()
  | WO.Scheduled_autonomous ->
    Alcotest.fail
      "bootstrap stimulus must not be reclassified from reactive to scheduled"

let test_preview_does_not_invent_wake_reason () =
  let preview_meta =
    { meta with
      Masc.Keeper_meta_contract.name = "preview-must-not-emit-turn-metrics"
    }
  in
  let segment_metric = Keeper_metrics.(to_string PromptSegmentBytes) in
  let segment_labels =
    [ "keeper", preview_meta.name; "segment", "system_prompt" ]
  in
  let instruction_hash_metric =
    Keeper_metrics.(to_string KeeperTurnInstructionHash)
  in
  check bool "fixture has no preview segment metric" true
    (Option.is_none
       (Otel_metric_store_core.get_metric_value
          segment_metric
          ~labels:segment_labels
          ()));
  check bool "fixture has no preview hash metric" true
    (Option.is_none
       (Otel_metric_store_core.get_metric_value
          instruction_hash_metric
          ~labels:[ "keeper", preview_meta.name ]
          ()));
  let { Prompt.world_state; _ } =
    Prompt.build_prompt_preview
      ~current_task:Inputs.No_current_task
      ~observation:base_observation
      ()
  in
  check bool "preview has no scheduler trigger" false
    (contains ~needle:"### Autonomous Trigger" world_state);
  check bool "preview does not emit segment metric" true
    (Option.is_none
       (Otel_metric_store_core.get_metric_value
          segment_metric
          ~labels:segment_labels
          ()));
  check bool "preview does not emit instruction hash" true
    (Option.is_none
       (Otel_metric_store_core.get_metric_value
          instruction_hash_metric
          ~labels:[ "keeper", preview_meta.name ]
          ()))

(* A Keeper subscribed to a Lane output learns about an unread retained
   observation from the turn prompt itself, on both the direct and the
   autonomous path. Every earlier case here passed [Ok (`List [])], so the
   layer's rendering of an actual notice was never pinned: it names the
   subscription, the reading position and the tool that reads it, and carries
   no source rows. An unreadable configuration is reported, not silenced. *)
let lane_notice =
  `Assoc
    [ ( "subscription",
        `Assoc
          [ "keeper_name", `String "imp";
            "run_id", `String "dos-demo";
            "installation_id", `String "dos-demo";
            "output_id", `String "guest" ] );
      "instance_id", `String "01a09f1b-1e11-7000-9e2e-3bf8e3ec79f0";
      "after_sequence", `Int 1;
      "latest_sequence", `Int 3;
      "new_observations", `Bool true;
      "replaced", `Bool false ]

let direct_context ~lane_updates =
  render_direct_context
      ~workspace_memory_access:None
      ~wiki_contents:Masc.Keeper_wiki_contents.Off
    ~lane_updates
    ~workspace_memory:Masc.Workspace_memory_ledger.Missing
    ~current_task:Inputs.No_current_task
    ~approval_authority_text:"approval authority"
    ~recent_direct_conversation_text:"recent owner message"
    ~worktree_text:"worktree state"
    ~telemetry_feedback_text:"telemetry state"
    ~turn_instructions_text:"turn instructions"

let check_lane_notice_rendered ~lane context =
  check int (lane ^ ": the subscription notice is rendered once") 1
    (count_occurrences ~needle:"Subscribed Lane observation references" context);
  check bool (lane ^ ": the notice names the installation and output") true
    (contains ~needle:"\"installation_id\":\"dos-demo\"" context
     && contains ~needle:"\"output_id\":\"guest\"" context);
  check bool (lane ^ ": the notice carries the reading position") true
    (contains ~needle:"\"after_sequence\":1" context
     && contains ~needle:"\"latest_sequence\":3" context);
  check bool (lane ^ ": the notice points at the reading tool") true
    (contains ~needle:"masc_lane_updates" context
     && contains ~needle:"operation=read" context)

let test_direct_turn_renders_an_unread_lane_notice () =
  check_lane_notice_rendered ~lane:"direct"
    (direct_context ~lane_updates:(Ok (`List [ lane_notice ])));
  check bool "direct: an empty notice list adds no lane section" false
    (contains ~needle:"Subscribed Lane observation references"
       (direct_context ~lane_updates:(Ok (`List []))));
  check bool "direct: an unreadable configuration is reported" true
    (contains ~needle:"Lane subscriptions unavailable"
       (direct_context ~lane_updates:(Error "lane-subscriptions.toml: parse error")))

let test_autonomous_turn_renders_an_unread_lane_notice () =
  let preview ~lane_updates =
    let { Prompt.world_state; _ } =
      Prompt.build_prompt_preview
        ~current_task:Inputs.No_current_task
        ~observation:base_observation
        ~lane_updates
        ()
    in
    world_state
  in
  check_lane_notice_rendered ~lane:"autonomous"
    (preview ~lane_updates:(Ok (`List [ lane_notice ])));
  check bool "autonomous: an empty notice list adds no lane section" false
    (contains ~needle:"Subscribed Lane observation references"
       (preview ~lane_updates:(Ok (`List []))))

(* AwaitingVerification does not hold a claim, so its heading must not imply
   active ownership. *)
let test_submitted_task_heading_does_not_claim_a_hold () =
  let task =
    make_task
      ~task_status:
        (Masc_domain.AwaitingVerification
           { assignee = "wake-context-keeper"
           ; started_at = "2026-07-07T01:00:00Z"
           ; submitted_at = "2026-07-07T02:00:00Z"
           ; verification_id = "vrf-task-42"
           })
      ()
  in
  let user = user_message ~current_task:task base_observation in
  check bool "not called held" false
    (contains ~needle:"Current Task (held by you)" user);
  check bool "the heading states what it is instead" true
    (contains
       ~needle:"### Current Task (submitted for verification)"
       user);
  check bool "the row still carries the task" true
    (contains ~needle:"- task-42 — Wire the wake-turn context" user);
  check bool "and its status" true
    (contains ~needle:"awaiting verification (submitted 2026-07-07T02:00:00Z)" user)

let test_in_progress_task_heading_still_says_held () =
  let task =
    make_task
      ~task_status:
        (Masc_domain.InProgress
           { assignee = "wake-context-keeper"; started_at = "2026-07-07T01:00:00Z" })
      ()
  in
  let user = user_message ~current_task:task base_observation in
  check bool "a task actually held is still called held" true
    (contains ~needle:"### Current Task (held by you)" user)

(* --- 3. Goal titles --- *)

let test_goal_summaries_render_titles () =
  let observation = { base_observation with active_goals = Ok [ "goal-x" ] } in
  let with_titles =
    user_message
      ~active_goal_summaries:(Ok
        [ { Prompt.summary_goal_id = "goal-x"
          ; summary_title = "Improve wake context"
          ; summary_priority = 3
          ; summary_created_at = "2026-09-02T01:00:00Z"
          ; summary_criterion = None
          ; summary_review_note = None
      ; summary_measurement = Ok None
          ; summary_verdict = Ok Prompt.No_verdict_for_current_criterion
          ; summary_phase = None
          ; summary_held_task_link = Prompt.Not_served_by_held_task
          }
        ])
      observation
  in
  check bool "id and title" true
    (contains ~needle:"- goal-x — Improve wake context" with_titles)

(* The layer renders only the summaries the caller resolved. The observation
   below carries an open goal id, but without summaries there is no title or
   criterion to show, so the layer is absent rather than built from bare ids. *)
let test_no_summaries_renders_no_goal_layer () =
  let observation = { base_observation with active_goals = Ok [ "goal-x" ] } in
  let bare = user_message observation in
  check bool "no Active Goals heading" false
    (contains ~needle:"### Active Goals" bare);
  check bool "no goal id from the observation" false
    (contains ~needle:"goal-x" bare)

(* The heading and the list are read off one list, so the keeper is never told
   it holds goals the block does not name. *)
let test_goal_heading_counts_what_the_block_lists () =
  let observation =
    { base_observation with active_goals = Ok [ "goal-a"; "goal-b" ] }
  in
  let user =
    user_message
      ~active_goal_summaries:(Ok
        [ { Prompt.summary_goal_id = "goal-a"
          ; summary_title = "Improve wake context"
          ; summary_priority = 3
          ; summary_created_at = "2026-09-02T01:00:00Z"
          ; summary_criterion = None
          ; summary_review_note = None
      ; summary_measurement = Ok None
          ; summary_verdict = Ok Prompt.No_verdict_for_current_criterion
          ; summary_phase = None
          ; summary_held_task_link = Prompt.Not_served_by_held_task
          }
        ])
      observation
  in
  check bool "heading counts the rendered goals" true
    (contains ~needle:"### Active Goals (1)" user);
  check bool "the rendered goal carries its title" true
    (contains ~needle:"- goal-a — Improve wake context" user);
  check bool "no goal is counted without being named" false
    (contains ~needle:"goal-b" user)

let test_task_identities_are_parsed_once_per_backlog_list () =
  let todo = (Masc_domain.Todo : Masc_domain.task_status) in
  let tasks =
    [ make_task ~task_status:todo ()
    ; { (make_task ~task_status:todo ()) with id = "task-43" }
    ]
  in
  let first = Inputs.tasks_with_identities_memoized tasks in
  let second = Inputs.tasks_with_identities_memoized tasks in
  check bool "the same list is answered from the memo" true (first == second);
  (match first with
   | Ok identities -> check int "every task keeps its identity" 2 (List.length identities)
   | Error reason -> fail reason);
  let changed = List.tl tasks in
  let third = Inputs.tasks_with_identities_memoized changed in
  check bool "a different list is parsed afresh" false (third == first);
  match third with
  | Ok identities -> check int "and answers for that list" 1 (List.length identities)
  | Error reason -> fail reason

let test_autonomous_turn_recovers_task_free_work_from_history () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "autonomous-work-context-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let config = Masc.Workspace.default_config base_path in
    let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
    let session = Masc.Keeper_context_core.create_session ~session_id:trace_id
      ~base_dir:(Masc.Keeper_fs.session_store_path config) in
    let turn n = Ids.Turn_ref.make ~trace_id ~absolute_turn:n in
    let persist n source role text metadata =
      Masc.Keeper_context_core_history.persist_message ~keeper_name:meta.name
        ~turn_ref:(turn n) ~source session
        { origin = Llm_provider.Types.Conversation; Agent_core.Types.role; content=[Text text]; name=None; tool_call_id=None; metadata} in
    let attribution = Masc.Keeper_input_speaker.metadata
        (Masc.Keeper_input_speaker.Person Masc.Keeper_input_speaker.Owner) in
    persist 1 Masc.Keeper_types_support.Direct_user User "Review PR-ongoing through verdict" attribution;
    persist 1 Masc.Keeper_types_support.Direct_assistant Assistant "Read producer; consumer remains" [];
    persist 2 Masc.Keeper_types_support.Internal_assistant Assistant "Consumer inspected; publish pending verdict next" [];
    let source = Masc.Keeper_recent_work.collect ~config ~meta in
    let tools = [artifact_reader ~base_path] in
    let project ?(tools=tools) ?(base_path=base_path) source =
      Masc.Keeper_recent_work.transmit ~base_path ~tools source in
    let read_evidence = function
      | Masc.Keeper_recent_work.Evidence text ->
        (match Tool_output.decode_from_agent_core text with
         | Tool_output.Decoded reference ->
           let result = Masc.Keeper_artifact_read.handle ~base_path
             ~args:(`Assoc ["sha256",`String reference.sha256; "offset",`Int 0;
                           "max_bytes",`Int Masc.Keeper_artifact_read.maximum_max_bytes]) in
           (match result.disposition,result.data with
            | Tool_result.Completed (),Some json -> Yojson.Safe.Util.(json |> member "content" |> to_string)
            | _ -> fail "the offered artifact reader could not recover recent work")
         | Tool_output.Not_marker -> text
         | Tool_output.Invalid_marker _ -> fail "invalid work artifact")
      | Absent | Preview _ | Unavailable _ -> fail "work evidence missing" in
    let recent_work = project source in
    let evidence = read_evidence recent_work in
    let decision = WO.keeper_cycle_decision
        ~event_queue_triggers:[WO.Bootstrap_stimulus] ~meta base_observation in
    let prepared = Prompt.prepare_prompt ~origin_channel:None ~turn_decision:decision
        ~current_task:Inputs.No_current_task ~observation:base_observation () in
    let prompt = Prompt.project_prompt prepared ~recent_work () in
    List.iter (fun text -> check bool ("history recovered: " ^ text) true
        (contains ~needle:text evidence))
      ["Review PR-ongoing through verdict"; "Read producer; consumer remains";
       "Consumer inspected; publish pending verdict next"; Ids.Turn_ref.to_string (turn 2)];
    check bool "host attribution remains off provider and artifact" false
      (contains ~needle:Agent_core.Types.Input_speaker.key (prompt.world_state ^ evidence));
    let preview = Prompt.build_prompt_preview ~current_task:Inputs.No_current_task
        ~recent_work ~observation:base_observation () in
    (match recent_work with Evidence text ->
      check bool "actual prompt carries the retrievable excerpt" true (contains ~needle:text prompt.world_state);
      check bool "preview renderer preserves transmission" true (contains ~needle:text preview.world_state)
     | _ -> fail "fixture has no excerpt");
    let unavailable = { source with Masc.Keeper_recent_work.autonomous_reply=Error "history unreadable" } in
    let degraded = read_evidence (project unavailable) in
    check bool "read failure remains visible" true (contains ~needle:"history unreadable" degraded);
    check bool "other source survives failure" true
      (contains ~needle:"Review PR-ongoing through verdict" degraded);
    let large_text = String.make 8000 'x' ^ " resume the remaining review" in
    persist 3 Masc.Keeper_types_support.Direct_user User large_text attribution;
    let large = Masc.Keeper_recent_work.collect ~config ~meta in
    let transmitted = project large in
    check bool "large request remains retrievable" true (contains ~needle:large_text (read_evidence transmitted));
    (match transmitted with Evidence text ->
       check bool "raw large body is not pinned" false (contains ~needle:large_text text);
       check bool "reference is smaller than original" true (String.length text < String.length large_text)
     | _ -> fail "large request did not produce a reference");
    (match project ~tools:[] large with Unavailable _ -> () | _ -> fail "missing reader admitted large pinned text");
    let unavailable_request = Prompt.project_prompt prepared ~recent_work:(project ~tools:[] large) () in
    let restored_request = Prompt.project_prompt prepared ~recent_work:transmitted () in
    check bool "a reused common product never inlines work without the actual artifact reader" false
      (contains ~needle:large_text unavailable_request.world_state);
    (match transmitted with Evidence reference ->
      check bool "restoring the actual reader reprojects its current retrievable work" true
        (contains ~needle:reference restored_request.world_state)
     | Absent | Preview _ | Unavailable _ -> fail "actual artifact publication was not preserved");
    check string "request capability changes do not replace the original user input"
      prompt.user_message restored_request.user_message;
    let blocked = Filename.concat base_path "blocked-blob-root" in
    Out_channel.with_open_bin blocked (fun out -> output_string out "not a directory");
    match project ~base_path:blocked large with
    | Unavailable _ -> ()
    | _ -> fail "storage failure admitted large pinned text")

;;

(* A workspace whose call log holds what [meta]'s Keeper calls. [turn] is one
   of its turns, [refused] logs a failed call, and [calls] are the tools the
   next turn is shown. *)
let with_call_log f =
  let open Masc in
  let module Actions = Masc.Keeper_own_recent_actions in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "cleared-conversation-" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Fs_compat.remove_tree base_path)
  @@ fun () ->
  Keeper_tool_call_log.init ~base_path ();
  let trace_id = meta.runtime.trace_id in
  let trace = Keeper_id.Trace_id.to_string trace_id in
  let turn absolute_turn = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn in
  let record = Keeper_session_record.place ~base_path ~keeper_name:meta.name in
  let refused number tool_name =
    Keeper_tool_call_log.log_call ~keeper_name:meta.name ~tool_name
      ~input:(`Assoc []) ~output_text:"refused" ~duration_ms:1.0 ~wire_outcome:Tool_result.Error
      ~trace_id:trace ~keeper_turn_id:number ()
  in
  let calls ~max_turns =
    Keeper_tool_call_log.flush_now ();
    match
      Result.bind (Keeper_session_record.conversation record ~trace_id) (fun conversation ->
        Actions.collect ~conversation ~keeper_name:meta.name ~max_turns)
    with
    | Error detail -> fail detail
    | Ok turns ->
      List.concat_map
        (fun (turn : Actions.turn) ->
           List.map (fun (call : Actions.call) -> call.tool) turn.calls)
        turns
  in
  f ~base_path ~record ~turn ~refused ~calls
;;

(* After the operator clears the history the chat and the call log still hold
   the rows of the ended conversation, under the same Keeper name and trace. *)
let test_a_cleared_conversation_stays_out_of_the_next_turn () =
  let open Masc in
  let module Scope = Masc.Keeper_world_observation_message_scope in
  with_call_log
  @@ fun ~base_path ~record ~turn ~refused ~calls ->
  let config = Workspace.default_config base_path in
  let take_turn number text =
    Keeper_chat_store.append_turn ~base_dir:base_path ~keeper_name:meta.name
      ~user_content:("asked for " ^ text) ~user_attachments:[]
      ~surface:(Surface_ref.Dashboard { session_id = None }) ~turn_ref:(turn number)
      ~assistant_content:("answered " ^ text) ();
    refused number ("tool_" ^ text)
  in
  let shown () =
    let chat =
      Scope.collect_recent_direct_conversation ~config ~meta ()
      |> List.map (fun (line : Scope.recent_direct_line) -> line.content)
    in
    chat, calls ~max_turns:10
  in
  let lines = pair (list string) (list string) in
  take_turn 1 "before";
  check lines "the running conversation"
    ([ "asked for before"; "answered before" ], [ "tool_before" ]) (shown ());
  let chat_end =
    match Keeper_chat_store.open_transcript ~base_dir:base_path ~keeper_name:meta.name with
    | Ok (Some transcript) -> transcript.rows_end
    | Ok None -> fail "the chat was not written"
    | Error detail -> fail detail
  in
  Masc_test_deps.clear_session_record record ~next_turn:(turn 2) ~chat_end;
  check lines "nothing of the ended one" ([], []) (shown ());
  take_turn 2 "after";
  check lines "the next one" ([ "asked for after"; "answered after" ], [ "tool_after" ]) (shown ())
;;

(* The log is read a window of rows long, and a full window can begin in the
   middle of a turn, so its first turn is dropped. Rows of the ended
   conversation in the window show that it begins before the running one. *)
let test_the_first_turn_after_a_clear_is_no_cut_one () =
  with_call_log
  @@ fun ~base_path:_ ~record ~turn ~refused ~calls ->
  for _ = 1 to 100 do
    refused 1 "tool_before"
  done;
  check (list string) "one turn fills the window" [] (calls ~max_turns:1);
  Masc_test_deps.clear_session_record record ~next_turn:(turn 2) ~chat_end:0;
  refused 2 "tool_after";
  check (list string) "the turn after the clear is shown" [ "tool_after" ] (calls ~max_turns:1)
;;

let test_prepared_prompt_keeps_turn_inputs_and_request_authority () =
  Eio_main.run (fun _ ->
    let module Ask = Masc.Keeper_ask in
    let held id = single_task
      {(make_task ~task_status:(Masc_domain.InProgress {assignee=meta.name;started_at="2026-10-17T00:00:00Z"}) ())
       with id} in
    let question =
      Ask.question
        ~question_id:"q-original"
        ~header:"original"
        ~prompt:"keep the original work?"
        ~choices:[]
        ~mode:Ask.Single
        ~free_text:(Ask.Free_text_allowed { hint = None })
      |> Result.get_ok
    in
    let original_ask =
      Ask.ask
        ~ask_id:"original-common-owner"
        ~keeper_name:meta.name
        ~questions:[ question ]
        ~context:"original answer"
        ~continuation:(Keeper_continuation_channel.unrouted "wake turn context fixture")
        ~asked_at:1.
        ()
      |> Result.get_ok
    in
    let answers =
      Ask.parse_answers
        ~ask:original_ask
        ~submissions:[ "q-original", Ask.Wrote "ORIGINAL_ASK_REPLY\nkeep the original work" ]
      |> Result.get_ok
    in
    let answer : WO.pending_board_event =
      {event_kind=WO.Ask_answered_row {answered_by=Masc.Keeper_input_speaker.Owner;
        answer_source_id=Some "keeper-ask:original-common-owner";
        input={original_ask; answers; answered_at=1.}};
       post_id="keeper-ask:original-common-owner";author="operator";title=Some "original answer";
       preview=Some "ORIGINAL_ASK_REPLY\nkeep the original work";hearth=None;post_kind=Masc.Board.System_post;
       updated_at=1.;explicit_mention=false;matched_targets=[];
       latest_external_author=None;latest_external_preview=None} in
    let observation = {base_observation with pending_board_events=[answer];
      own_recent_actions=Ok [action_turn 6 [call ~source_position:0 ~tool:"keeper_task_done"
        ~input:"ORIGINAL_ACTION_INPUT" ~outcome:(Masc.Keeper_own_recent_actions.Failed_call (Some "unverified"))]]} in
    (* An Ask answer names a kind of speaker, not an account: the message that
       quotes it carries a writer nobody recorded (RFC §3.5). *)
    let writer_kinds observation =
      Prompt.autonomous_user_message_writers observation
      |> List.map (fun identity ->
        Yojson.Safe.Util.(
          Masc.Outside_text_writer.identity_to_json identity |> member "kind" |> to_string)) in
    check (list string) "a wake that quotes an answered Ask carries an unknown writer"
      [ "unknown" ] (writer_kinds observation);
    check (list string) "a wake that quotes no row names no writer" [] (writer_kinds base_observation);
    let decision = WO.keeper_cycle_decision ~meta observation in
    let fresh_decision = WO.keeper_cycle_decision ~meta base_observation in
    let memory = Masc.Workspace_memory_ledger.Available
      {ledger_sha256="original-ledger";claim_count=1;conflict_count=0;classified_count=1;
       excluded_count=0;building=Ok None;
       briefing=Ok (Masc.Workspace_memory_briefing.Current {source_ids=["c1"];text="UNSELECTED_PRIVATE_BODY"})} in
    let prepared = Prompt.prepare_prompt ~origin_channel:None ~turn_decision:decision ~current_task:(held "task-original-owner")
        ~workspace_memory:memory ~wiki_contents:one_wiki_page ~observation () in
    let foreign = Prompt.prepare_prompt ~origin_channel:None ~turn_decision:fresh_decision ~current_task:(held "task-other-owner")
        ~observation:base_observation () in
    ignore (Prompt.project_prompt foreign ());
    let layer parts name =
      let open Yojson.Safe.Util in
      Masc.Keeper_context_layers.receipt_to_json parts.Prompt.world_partition
      |> member "spans" |> to_list |> List.find_opt (fun span ->
        member "layer" (member "source" span) = `String name) in
    let check_spans (parts : Prompt.turn_prompt_parts) =
      let open Yojson.Safe.Util in
      let receipt = Masc.Keeper_context_layers.receipt_to_json parts.world_partition in
      check int "receipt belongs to these exact request bytes" (String.length parts.world_state)
        (receipt |> member "bytes" |> to_int);
      receipt |> member "spans" |> to_list |> List.iter (fun span ->
        let offset = span |> member "offset" |> to_int in
        let bytes = span |> member "bytes" |> to_int in
        let actual = String.sub parts.world_state offset bytes in
        check string "each reassembled span names its actual UTF8 content"
          (span |> member "sha256" |> to_string)
          Agent_core_sha256.(digest_string actual |> to_hex)) in
    let access offered deferred loader_alive = shared_reader_access ~offered ~deferred ~loader_alive in
    let project access = Prompt.project_prompt prepared ~workspace_memory_access:access
        ~recent_work:(Masc.Keeper_recent_work.Evidence "최근 작업 근거: 🐾 원래 목표 계속") () in
    let unavailable = access [] [] false in
    let direct = access ["keeper_workspace_memory_read";"keeper_wiki_read"] [] false in
    let discoverable = access ["keeper_tool_search"] ["keeper_workspace_memory_read";"keeper_wiki_read"] true in
    let original = project unavailable in
    let direct_request,deferred_request = Eio.Fiber.pair
        (fun () -> project direct) (fun () -> project discoverable) in
    List.iter (fun (access,parts) ->
      check_spans parts;
      check bool "interleaved preparation retains the original Task" true
        (contains ~needle:"task-original-owner" parts.Prompt.world_state);
      check bool "another preparation's Task is never adopted" false
        (contains ~needle:"task-other-owner" parts.world_state);
      check string "the original answered Ask remains the durable input" original.user_message parts.user_message;
      check bool "answer source identity remains present" true
        (contains ~needle:answer.post_id parts.user_message);
      List.iter (fun expected -> check bool "current request access reaches its own dynamic layers" true
        (contains ~needle:expected parts.world_state))
        [Option.get (Prompt.format_workspace_memory_observation ~access memory);
         Option.get (Prompt.format_wiki_observation ~access one_wiki_page)];
      check bool "memory body is not promoted into unsolicited context" false
        (contains ~needle:"UNSELECTED_PRIVATE_BODY" parts.world_state);
      check bool "shared common Task span remains identical across request routes" true
        (layer original "current_task" = layer parts "current_task"))
      [unavailable,original;direct,direct_request;discoverable,deferred_request];
    let failed = Prompt.project_prompt prepared
        ~own_recent_actions:(Error "CURRENT_HISTORY_UNAVAILABLE") () in
    check bool "per-request history failure remains visible" true
      (contains ~needle:"CURRENT_HISTORY_UNAVAILABLE" failed.world_state);
    let restored = project direct in
    check bool "an unavailable source does not replace the immutable original action source" true
      (contains ~needle:"ORIGINAL_ACTION_INPUT" restored.world_state);
    check bool "a later request does not borrow the previous route" true
      (original.world_state = (project unavailable).world_state);
    let fresh = Prompt.prepare_prompt ~origin_channel:None ~turn_decision:fresh_decision ~current_task:Inputs.No_current_task
        ~observation:base_observation () |> fun prepared -> Prompt.project_prompt prepared () in
    check bool "a fresh consumed wake does not reinsert an earlier answer" false
      (contains ~needle:answer.post_id fresh.user_message))
;;

let test_prepared_direct_context_keeps_original_work_and_request_routes () =
  Eio_main.run (fun _ ->
    let memory = Masc.Workspace_memory_ledger.Available
      { ledger_sha256 = "direct-original-ledger"; claim_count = 1;
        conflict_count = 0; classified_count = 1;
        excluded_count = 0; building = Ok None;
        briefing = Error "PRIVATE_BRIEFING_READ_FAILURE" } in
    let prepare ~task_id ~conversation ~workspace_memory ~wiki_contents =
      let task =
        { (make_task ~task_status:(Masc_domain.InProgress
             { assignee = meta.name; started_at = "2026-10-17T00:00:00Z" }) ())
          with id = task_id } in
      Direct_context.prepare ~direct_input_source:None
        ~active_goal_summaries:(Ok []) ~current_task:(single_task task)
        ~workspace_memory ~wiki_contents
        ~lane_updates:(Ok (`List [lane_notice]))
        ~approval_authority_text:"ORIGINAL_APPROVAL_OBSERVATION\n"
        ~recent_direct_conversation_text:conversation
        ~worktree_text:"ORIGINAL_WORKTREE\n"
        ~telemetry_feedback_text:"ORIGINAL_TELEMETRY\n"
        ~turn_instructions_text:"  ORIGINAL_INSTRUCTIONS  " () in
    let conversation = "  원래 질문의 답변 🐾\n원래 작업을 계속  " in
    let prepared = prepare ~task_id:"direct-original-task" ~conversation
        ~workspace_memory:memory ~wiki_contents:one_wiki_page in
    let no_tools = shared_reader_access ~offered:[] ~deferred:[] ~loader_alive:false in
    let direct = shared_reader_access
        ~offered:["keeper_workspace_memory_read"; "keeper_wiki_read"]
        ~deferred:[] ~loader_alive:false in
    let discoverable = shared_reader_access ~offered:["keeper_tool_search"]
        ~deferred:["keeper_workspace_memory_read"; "keeper_wiki_read"] ~loader_alive:true in
    let project access = Direct_context.project prepared ~workspace_memory_access:access in
    let initial = project None in
    let foreign = prepare ~task_id:"direct-foreign-task" ~conversation:"FOREIGN_CONVERSATION"
        ~workspace_memory:Masc.Workspace_memory_ledger.Missing
        ~wiki_contents:Masc.Keeper_wiki_contents.Off in
    ignore (Direct_context.project foreign ~workspace_memory_access:(Some direct));
    let direct_request, discoverable_request = Eio.Fiber.pair
        (fun () -> project (Some direct)) (fun () -> project (Some discoverable)) in
    List.iter (fun (access, context) ->
      List.iter (fun needle -> check bool "the request retains original work bytes" true
        (contains ~needle context))
        ["direct-original-task";
         conversation; "ORIGINAL_APPROVAL_OBSERVATION\n"; "ORIGINAL_WORKTREE\n";
         "ORIGINAL_TELEMETRY\n"; "  ORIGINAL_INSTRUCTIONS  "];
      check_lane_notice_rendered ~lane:"prepared direct request" context;
      List.iter (fun needle -> check bool "foreign work and private read failure stay out" false
        (contains ~needle context))
        ["direct-foreign-task"; "FOREIGN_CONVERSATION"; "PRIVATE_BRIEFING_READ_FAILURE"];
      List.iter (fun fragment -> check bool "reader guidance belongs to this exact request" true
        (contains ~needle:(Option.get fragment) context))
        [Prompt.format_workspace_memory_observation ?access memory;
         Prompt.format_wiki_observation ?access one_wiki_page])
      [None, initial; Some no_tools, project (Some no_tools);
       Some direct, direct_request; Some discoverable, discoverable_request];
    let unavailable_memory = Masc.Workspace_memory_ledger.Unavailable "PRIVATE_LEDGER_FAILURE" in
    let unavailable_wiki = Masc.Keeper_wiki_contents.Unlisted "PRIVATE_WIKI_FAILURE" in
    let failed = prepare ~task_id:"direct-failed-source-task" ~conversation:"CURRENT_CONVERSATION"
        ~workspace_memory:unavailable_memory ~wiki_contents:unavailable_wiki
      |> fun prepared -> Direct_context.project prepared ~workspace_memory_access:(Some direct) in
    List.iter (fun needle -> check bool "a new preparation carries its own current work" true
      (contains ~needle failed)) ["direct-failed-source-task"; "CURRENT_CONVERSATION"];
    List.iter (fun fragment -> check bool "unavailable source stays unavailable" true
      (contains ~needle:(Option.get fragment) failed))
      [Prompt.format_workspace_memory_observation ~access:direct unavailable_memory;
       Prompt.format_wiki_observation ~access:direct unavailable_wiki];
    List.iter (fun needle -> check bool "fresh failed sources borrow no old targets or private causes" false
      (contains ~needle failed))
      ["direct-original-ledger"; "pm-setlist.md"; "PRIVATE_LEDGER_FAILURE";
       "PRIVATE_WIKI_FAILURE"; conversation];
    check string "interleaved and failed preparations never mutate the original projection"
      initial (project None))
;;

let () =
  init_prompt_config_for_tests ();
  init_runtime_default_for_tests ();
  run "keeper_wake_turn_context"
    [
      ("prepared prompt ownership", [test_case "common turn input survives request-specific access and source failure" `Quick
          test_prepared_prompt_keeps_turn_inputs_and_request_authority;
        test_case "direct work survives interleaved preparation and changing request routes" `Quick
          test_prepared_direct_context_keeps_original_work_and_request_routes]);
      ( "current task layer",
        [
          test_case "renders id, status, and handoff" `Quick
            test_current_task_section_renders;
          test_case "absent without a held task" `Quick
            test_current_task_section_absent_without_task;
          test_case "unavailable backlog remains explicit" `Quick
            test_current_task_unavailable_is_explicit;
          test_case "dangling task id remains explicit" `Quick
            test_current_task_missing_is_explicit;
          test_case "recovery task is explicitly non-authoritative" `Quick
            test_recovered_current_task_is_non_authoritative;
          test_case "direct and autonomous turns show only other held IDs" `Quick
            test_other_held_task_ids_follow_primary_ownership;
          test_case "direct reply receives the held task and handoff" `Quick
            test_direct_turn_reuses_current_task_context;
          test_case "direct reply invents no task when none is held" `Quick
            test_direct_turn_has_no_synthetic_task_context;
          test_case "a direct turn's context pieces keep their order and bytes" `Quick
            test_direct_turn_pieces_keep_their_order_and_bytes;
          test_case "direct reply discovers shared proposal with source uncertainty" `Quick
            test_direct_turn_discovers_published_workspace_memory;
          test_case "workspace memory distinguishes briefing freshness and availability" `Quick
            test_workspace_memory_observation_distinguishes_briefing_states;
          test_case "shared retrieval follows actual request access" `Quick
            test_shared_retrieval_route_follows_actual_request_access;
          test_case "wiki contents come from the pages, not index.md" `Quick
            test_wiki_contents_come_from_the_pages_not_index_md;
          test_case "wiki route follows actual request access" `Quick
            test_wiki_route_follows_actual_request_access;
          test_case "wiki paragraph needs pages and hides listing errors" `Quick
            test_wiki_paragraph_needs_pages_and_hides_listing_errors;
          test_case "build_prompt carries the wiki layer and its receipt span" `Quick
            test_build_prompt_carries_the_wiki_layer;
          test_case "shared storage route follows actual request access" `Quick
            test_shared_storage_route_follows_actual_request_access;
          test_case "shared storage emits zero bytes when empty or on error" `Quick
            test_shared_storage_absent_when_empty_or_error;
          test_case "shared storage reaches direct and autonomous turns and updates on revoke" `Quick
            test_shared_storage_reaches_direct_and_autonomous_turns_live;
          test_case "unresolved goal keeps one stable safety contract" `Quick
            test_open_goal_store_keeps_one_stable_safety_contract;
        ] );
      ( "work continuation", [test_case "task-free work reaches the next autonomous prompt" `Quick
          test_autonomous_turn_recovers_task_free_work_from_history
        ; test_case "a cleared conversation stays out of the next turn" `Quick
          test_a_cleared_conversation_stays_out_of_the_next_turn
        ; test_case "the first turn after a clear is no cut one" `Quick
          test_the_first_turn_after_a_clear_is_no_cut_one ] );
      ( "threaded turn decision",
        [
          test_case "stimulus decision renders wake reason" `Quick
            test_threaded_stimulus_decision_renders_wake_reason;
          test_case "a woken turn hears where its text goes" `Quick
            test_woken_turn_hears_where_its_text_goes;
          test_case "bootstrap keeps the reactive channel" `Quick
            test_bootstrap_stimulus_keeps_reactive_channel;
          test_case "preview invents no wake reason" `Quick
            test_preview_does_not_invent_wake_reason;
        ] );
      ( "subscribed lane observations reach the turn prompt",
        [
          test_case "the direct turn renders an unread notice" `Quick
            test_direct_turn_renders_an_unread_lane_notice;
          test_case "the autonomous turn renders an unread notice" `Quick
            test_autonomous_turn_renders_an_unread_lane_notice;
        ] );
      ( "current task heading states the status",
        [
          test_case "a submitted task is not called held" `Quick
            test_submitted_task_heading_does_not_claim_a_hold;
          test_case "an in-progress task is still called held" `Quick
            test_in_progress_task_heading_still_says_held;
        ] );
      ( "own recent actions carry arguments on refusals",
        [
          test_case "a successful call replays no argument body" `Quick
            test_successful_call_arguments_are_not_replayed;
          test_case "a refused call keeps what was sent" `Quick
            test_refused_call_keeps_its_arguments;
          test_case "failed payloads remain retrievable through the offered reader" `Quick
            test_failed_payloads_remain_retrievable;
          test_case "repeated refusals collapse into one digest row" `Quick
            test_failure_digest_dedupes_and_counts;
          test_case "successful calls with one attribution share a row, none is dropped" `Quick
            test_successful_calls_with_one_attribution_share_a_row;
          test_case "unknown occurrences and interleaved failures retain source order" `Quick
            test_action_occurrences_keep_source_order;
          test_case "task switch preserves action provenance and separate digests" `Quick
            test_action_provenance_survives_task_switch;
          test_case "no digest block without refusals" `Quick
            test_no_digest_without_failures;
          test_case "a refused input carrying the reserved _blob key is named, never replayed" `Quick
            test_refused_artifact_reference_input_is_not_replayed;
          test_case "a row without its input form is kept, never read as arguments" `Quick
            test_a_row_without_its_input_form_is_not_read_as_arguments;
        ] );
      ( "goal titles",
        [
          test_case "summaries render titles, unresolved ids stay bare" `Quick
            test_goal_summaries_render_titles;
          test_case "the heading counts what the block lists" `Quick
            test_goal_heading_counts_what_the_block_lists;
          test_case "no summaries renders no layer" `Quick
            test_no_summaries_renders_no_goal_layer;
        ] );
      ( "backlog task identities",
        [
          test_case "parsed once per physical task list" `Quick
            test_task_identities_are_parsed_once_per_backlog_list;
        ] );
    ]
