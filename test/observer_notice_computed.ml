(** The steps that name a change, done for real (RFC
    a-notice-names-the-read-that-changed §5.2).

    A step's [change] names an action. This module does it in a test workspace
    and compares what the server made with what the script says:

    - the raw events and what the server reads from them, the hook inputs and
      the direct commits, with the step's inputs. The name test derives the
      notices from those inputs.
    - the computed reads whose answer is different afterwards, with the step's
      [reads]. Each read is asked with the query text the Dashboard sends.

    Every mismatch of every script is reported at once.

    Of the observers the server installs at boot ([Server_runtime_bootstrap]),
    only the event queue's is here. What the health snapshot, the Patchbay
    runtime's hooks and the activity capture announce on their own is not
    seen; routing a step calls itself is. The patchbay watchers are not here
    either: the script declares their notices (a dataset frame with [via]).
    This test shows the patchbay answer they stand for moves. *)

open Alcotest
open Masc
open Observer_notice_steps

type workspace = {
  sw : Eio.Switch.t;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  config : Workspace.config;
  owners : (string * Keeper_owner.t) list;
}

let ok what to_string = function
  | Ok value -> value
  | Error error -> failf "%s: %s" what (to_string error)

(* {2 What a change does} *)

let plain_line () : Keeper_event_queue.stimulus =
  { post_id = "plain-line"
  ; urgency = Keeper_event_queue.Normal
  ; arrived_at = Time_compat.now ()
  ; payload = Bootstrap
  }

let enqueue_plain_line { config; _ } keeper =
  Keeper_registry_event_queue.enqueue_durable_result ~base_path:config.base_path keeper
    (plain_line ())
  |> ok (keeper ^ "'s queue") Fun.id

(* The operator cancels the one line the queue holds, a plain line or a cable's. *)
let cancel_the_line { config; _ } keeper =
  let base_path = config.base_path in
  match
    Keeper_registry_event_queue.pending_selections_result ~base_path keeper
    |> ok (keeper ^ "'s queue") Fun.id
  with
  | [ line ] ->
      let cancellation : Keeper_registry_event_queue.accepted_cancellation =
        { source = line.source
        ; source_incarnation = line.admitted_revision
        ; operator_operation_id = "cancel-the-line"
        ; reason = "the operator cancels the line"
        }
      in
      (match
         Keeper_registry_event_queue.cancel_pending_accepted_result ~base_path keeper
           ~applied_at:(Time_compat.now ()) ~cancellation
         |> ok (keeper ^ "'s cancel") Fun.id
       with
       | Keeper_registry_event_queue.Transition_applied _ -> ()
       | Transition_already_applied _ | Transition_committed_followup_failed _ ->
           failf "%s's line was not cancelled" keeper)
  | lines -> failf "%s holds %d lines, not one to cancel" keeper (List.length lines)

let call_id keeper = "call-" ^ keeper
let approval_id keeper = "approval-" ^ keeper

(* The turn that asks blocks until the answer, so the wait runs beside the
   steps. One that is never settled ends with the workspace. *)
let open_approval_wait { sw; clock; config; _ } keeper =
  let listed, set_listed = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
      ignore
        (Keeper_tool_approval_registry.await ~base_path:config.base_path
           (Keeper_tool_approval_registry.shared ())
           ~clock ~on_registered:(Eio.Promise.resolve set_listed) ~keeper_name:keeper
           ~tool_call_id:(call_id keeper) ~approval_id:(approval_id keeper)
           ~tool_name:"Execute" ~args:"{}" ~question:"Run Execute?"
           ~because:"the step asks" ~timeout_sec:600.
          : Keeper_tool_approval_registry.outcome);
      `Stop_daemon);
  Eio.Promise.await listed

let settle_approval_wait { config; _ } keeper =
  if
    not
      (Keeper_tool_approval_registry.settle ~base_path:config.base_path
         (Keeper_tool_approval_registry.shared ())
         ~keeper_name:keeper ~tool_call_id:(call_id keeper)
         ~approval_id:(approval_id keeper) Keeper_tool_approval_registry.Approve)
  then failf "%s has no approval wait to settle" keeper

let submit_gate_request { config; _ } keeper =
  ignore
    (Keeper_approval_queue.submit_pending ~keeper_name:keeper ~tool_name:"Execute"
       ~input:(`Assoc []) ~call_summary:None ~base_path:config.base_path
       ~origin:Keeper_approval_origin.unavailable ()
     |> ok (keeper ^ "'s Gate request") Keeper_approval_queue_result.storage_error_to_string
      : Keeper_approval_queue_result.pending_submission)

let resolve_gate_request { config; _ } keeper =
  let base_path = config.base_path in
  match
    Keeper_approval_queue.list_pending_entries_for_workspace ~base_path
    |> ok "the Gate queue" Keeper_approval_queue_result.storage_error_to_string
  with
  | [ request ] when String.equal request.keeper_name keeper ->
      ignore
        (Keeper_approval_queue.resolve_with_policy ~base_path ~id:request.id
           ~decision:Keeper_approval_queue_rules_types.Decision.Approve
           ~source:Keeper_approval_queue_rules_types.Human_operator ()
         |> ok (keeper ^ "'s Gate decision") Keeper_approval_queue.resolve_error_to_string
          : Keeper_approval_queue_result.resolution_result)
  | requests -> failf "the Gate holds %d requests, not one of %s" (List.length requests) keeper

(* The script's patchbay ({!declare_patchbay}): k1 is the only member of a group,
   so its phase moves a lamp; one cable carries a submitted Task to k2. k3's
   turns are a bystander's. *)
let lamp_group = "lamps"
let group_members = [ "k1" ]
let cable_receiver = "k2"

(* Routing delivers a row to [keeper] through the cable, as a submitted Task
   sends it. The step names the event. *)
let deliver_cable_line { config; _ } ~event_id keeper =
  if not (String.equal keeper cable_receiver) then
    failf "the cable delivers to %s, not to %s" cable_receiver keeper;
  let envelope : Patchbay_signal.trigger_envelope =
    { event_id
    ; source = Patchbay_first_class.Mod_tasks
    ; subject_key = "task-" ^ event_id
    ; fact = Patchbay_signal.Task_submitted
    ; refs =
        [ { Patchbay_first_class.kind = Patchbay_first_class.Task_ref
          ; id = "task-" ^ event_id
          ; revision_digest = "rev-1"
          }
        ]
    ; actor = Some "submitter"
    }
  in
  let held () =
    Keeper_registry_event_queue.pending_selections_result ~base_path:config.base_path keeper
    |> ok (keeper ^ "'s queue") Fun.id |> List.length
  in
  let before = held () in
  check int (keeper ^ " is woken by the one cable") 1
    (List.length (Patchbay_runtime.emit_trigger ~config ~now:(Time_compat.now ()) envelope));
  check int (keeper ^ "'s queue holds the cable's row") (before + 1) (held ())

(* A successful turn settles the one row it was given. *)
let take_the_line { config; _ } keeper =
  let base_path = config.base_path in
  match
    Keeper_registry_event_queue.pending_selections_result ~base_path keeper
    |> ok (keeper ^ "'s queue") Fun.id
  with
  | [ selection ] -> (
      match
        Keeper_registry_event_queue.terminalize_pending_turn_completed_result ~base_path keeper
          ~applied_at:(Time_compat.now ()) ~selection
        |> ok (keeper ^ "'s turn completion") Fun.id
      with
      | Keeper_registry_event_queue.Turn_source_acked (Keeper_registry_event_queue.Acked _) -> ()
      | Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Already_acked _)
      | Keeper_registry_event_queue.Turn_selection_withdrawn ->
          failf "%s's turn did not take its line" keeper
      | Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Ack_committed_followup_failed { detail; _ }) ->
          failf "%s's turn took its line, then: %s" keeper detail)
  | lines -> failf "%s holds %d lines, not one to take" keeper (List.length lines)

let change_phase { config; _ } keeper ~from ~into =
  let event =
    match into with
    | "paused" -> Keeper_state_machine.Operator_pause
    | "running" -> Keeper_state_machine.Operator_resume
    | other -> failf "no operator command takes %s to %s" keeper other
  in
  let moved =
    Keeper_registry.dispatch_event ~base_path:config.base_path keeper event
    |> ok (keeper ^ "'s phase") Keeper_state_machine.transition_error_to_string
  in
  check (pair string string) (keeper ^ "'s phase moves as the step says") (from, into)
    ( Keeper_state_machine.phase_to_string moved.prev_phase
    , Keeper_state_machine.phase_to_string moved.new_phase )

(* One scheduled turn that succeeds. The Owner holds the slot and the registry
   opens and closes the turn. The last three calls are the heartbeat cycle's
   own, repeated here ([record_pulse], then the cycle report): the cycle itself
   would call a model. What they make is checked against this copy of the cycle,
   not the cycle. The turn record and the metrics row a real turn writes are not
   made, and the scripts leave them out. *)
let run_turn ?(while_running = ignore) { config; owners; _ } keeper =
  let base_path = config.base_path in
  let turn () =
    let observation_token = Keeper_turn_observation_token.fresh () in
    Keeper_registry.mark_turn_started ~observation_token ~base_path
      ~wake:Keeper_registry_types.Proactive_tick ~turn_id:1 keeper;
    while_running ();
    Keeper_registry.mark_turn_finished ~observation_token ~base_path keeper;
    Keeper_turn_pulse.record ~base_path ~keeper_name:keeper ~at:(Time_compat.now ())
      ~cause:Keeper_turn_pulse.Scheduled Keeper_turn_pulse.Turn_ok;
    Keeper_row_broadcast.changed ~keeper_name:keeper;
    Keeper_turn_broadcast.succeeded ~keeper_name:keeper ~elapsed_ms:1200
  in
  match
    Keeper_owner.run_autonomous_turn (List.assoc keeper owners) turn
    |> ok (keeper ^ "'s turn") Keeper_owner.error_to_string
  with
  | `Ran () -> ()
  | `Busy _ | `Interrupted -> failf "%s's turn did not run" keeper

let change_of step = Json.member "change" step

let perform workspace step =
  let change = change_of step in
  let keeper = field_text change "keeper" in
  match field_text change "do" with
  | "queue_enqueue_plain" -> enqueue_plain_line workspace keeper
  | "queue_cancel_by_operator" -> cancel_the_line workspace keeper
  | "cable_deliver" -> deliver_cable_line workspace ~event_id:(step_id step) keeper
  | "tool_approval_await" -> open_approval_wait workspace keeper
  | "tool_approval_settle" -> settle_approval_wait workspace keeper
  | "gate_submit" -> submit_gate_request workspace keeper
  | "gate_resolve" -> resolve_gate_request workspace keeper
  | "phase" ->
      change_phase workspace keeper ~from:(field_text change "from")
        ~into:(field_text change "to")
  | "turn" -> run_turn workspace keeper
  | "turn_takes_line" ->
      run_turn ~while_running:(fun () -> take_the_line workspace keeper) workspace keeper
  | other -> failf "%s: no change %s in this test" (step_id step) other

(* {2 What came out} *)

(* The server leaves out a commit of another workspace. *)
let commit_notice ~base_path = function
  | Dashboard_observation_commit.Workspace { base_path = owner; payload } ->
      if String.equal (Fs_compat.realpath_lenient owner) (Fs_compat.realpath_lenient base_path)
      then Some (notice_json payload)
      else None
  | Dashboard_observation_commit.Process topic ->
      Some (notice_json { Sse_event.Types.topic; scope = `Workspace })

(* The inputs the server takes in while [act] runs. The queue's own event comes
   from a daemon that waits for the write ([Server_keeper_event_queue_broadcast]),
   so it gets one turn of the scheduler before the count ends. *)
let inputs_during ~base_path act =
  let raw = ref [] and inputs = ref [] and commits = ref [] in
  let add seen item = seen := item :: !seen in
  Eio.Switch.run (fun sw ->
      Eio.Switch.on_release sw
        (Sse.subscribe_publication_inputs (add raw));
      Input.subscribe ~sw ~base_path (add inputs);
      Eio.Switch.on_release sw (Dashboard_observation_commit.subscribe (add commits));
      act ();
      Eio.Fiber.yield ());
  let parsed = List.filter_map Input.of_event !raw in
  { parsed
  ; hooked = List.filter (fun input -> not (List.mem input parsed)) !inputs
  ; commits = List.filter_map (commit_notice ~base_path) !commits
  ; raw = !raw
  }

(* A read this test asks before and after a change. [clock_fields] move with the
   clock alone (RFC §2.2). *)
type read = {
  name : string;
  operation : string;
  variables : Yojson.Safe.t;
  clock_fields : string list;
}

let computed_reads =
  [ { name = "tool_approvals"
    ; operation = "KeeperToolApprovalsQuery"
    ; variables = `Assoc []
    ; clock_fields = []
    }
  ; { name = "gate_queue"
    ; operation = "DashboardGateQueueQuery"
    ; variables = `Assoc []
    ; clock_fields = [ "waitingSec" ]
    }
  ; { name = "pulse_keepers"
    ; operation = "PulseDataKeepersQuery"
    ; variables = `Assoc [ "fresh", `Bool true ]
    ; clock_fields = [ "runtimePathRest"; "candleBalanceMilli" ]
    }
  ; { name = "patchbay"
    ; operation = "PatchbayRelayQuery"
    ; variables = `Assoc []
    ; clock_fields = []
    }
  ]

(* Relay writes an operation's id on one line, as a member of the artifact's
   object: ["id": "<SHA-256 of the text>"]. The text is the value under that id
   in the file of persisted documents (RFC the-registry-knows-who-reads-each-field
   §3.5). *)
let generated_dir = "../dashboard/src/__generated__"

let query_text operation =
  let file = Filename.concat generated_dir (operation ^ ".graphql.ts") in
  let lines = In_channel.with_open_bin file In_channel.input_lines |> List.map String.trim in
  match List.filter (String.starts_with ~prefix:"\"id\": ") lines with
  | [ line ] ->
      let member =
        if String.ends_with ~suffix:"," line then String.sub line 0 (String.length line - 1)
        else line
      in
      let id = Yojson.Safe.from_string ("{" ^ member ^ "}") |> Json.member "id" |> Json.to_string in
      Yojson.Safe.from_file (Filename.concat generated_dir "persisted-documents.json")
      |> Json.member id |> Json.to_string
  | lines -> failf "%s has %d \"id\" lines" file (List.length lines)

let rec without fields = function
  | `Assoc members ->
      `Assoc
        (List.filter_map
           (fun (name, value) ->
             if List.mem name fields then None else Some (name, without fields value))
           members)
  | `List items -> `List (List.map (without fields) items)
  | json -> json

let answer config read =
  let response =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper:(fun _ -> true)
      ~allow_mutations:false ~variables_json:read.variables
      ~query:(query_text read.operation) ()
  in
  let body = Yojson.Safe.from_string response.body in
  match response.status, Json.member "errors" body with
  | `OK, `Null -> without read.clock_fields (Json.member "data" body)
  | _ -> failf "%s: %s" read.operation response.body

(* {2 Against the script} *)

(* What only the server made, and what only the script says. *)
let differences ~step ~what ~text ~same ~scripted ~seen =
  let unscripted =
    List.filter (fun item -> not (List.exists (fun said -> same said item) scripted)) seen
  in
  let unseen = List.filter (fun said -> not (List.exists (same said) seen)) scripted in
  List.map (fun item -> Printf.sprintf "%s: the script leaves out the %s %s" step what (text item))
    unscripted
  @ List.map
      (fun said -> Printf.sprintf "%s: the change does not make the %s %s" step what (text said))
      unseen

(* A script writes the fields its readers look at, and a time of its own. *)
let rec is_written_as said made =
  match said, made with
  | `Assoc fields, `Assoc _ ->
      List.for_all
        (fun (name, value) ->
          String.equal name "ts_unix" || is_written_as value (Json.member name made))
        fields
  | _ -> Yojson.Safe.equal said made

let is_the_scripted_event (said : Sse.external_event) (made : Sse.external_event) =
  said.ext_about = made.ext_about && is_written_as said.ext_payload made.ext_payload

let event_text (event : Sse.external_event) =
  let about =
    match event.ext_about with
    | Sse.About.Workspace -> "the workspace"
    | Sse.About.Keeper keeper -> Authz_types.Engine_name.to_string keeper
    | Sse.About.Operators -> "the operators"
  in
  Printf.sprintf "%s about %s" (Yojson.Safe.to_string event.ext_payload) about

let input_notices input =
  Server_dashboard_observation_broadcast.observations input
  |> List.map notice_json |> String.concat " "

let is_computed (_, basis) = basis = `String "computed"
let is_asked (name, _) = List.exists (fun read -> String.equal read.name name) computed_reads

let listed_reads which step = Json.member "reads" step |> Json.to_assoc |> List.filter which

let read_text (name, basis) =
  Printf.sprintf "%s, marked %s" name (Yojson.Safe.to_string basis)

(* Without a change nothing computes a read, so the step may only declare it. *)
let never_computed step =
  List.map
    (fun (name, _) ->
      Printf.sprintf "%s: %s is marked computed, but the step has no change" (step_id step) name)
    (listed_reads is_computed step)

let mismatches workspace step =
  let answers () =
    List.map (fun read -> read.name, answer workspace.config read) computed_reads
  in
  let before = answers () in
  let made =
    inputs_during ~base_path:workspace.config.base_path (fun () -> perform workspace step)
  in
  let changed =
    List.filter_map
      (fun (name, answer) ->
        if Yojson.Safe.equal answer (List.assoc name before) then None
        else Some (name, `String "computed"))
      (answers ())
  in
  let said = inputs_of step in
  let step_name = step_id step in
  differences ~step:step_name ~what:"raw event" ~text:event_text ~same:is_the_scripted_event
    ~scripted:said.raw ~seen:made.raw
  @ differences ~step:step_name ~what:"input read from an event that makes" ~text:input_notices
      ~same:( = ) ~scripted:said.parsed ~seen:made.parsed
  @ differences ~step:step_name ~what:"hook input that makes" ~text:input_notices ~same:( = )
      ~scripted:said.hooked ~seen:made.hooked
  @ differences ~step:step_name ~what:"direct commit" ~text:Fun.id ~same:String.equal
      ~scripted:said.commits ~seen:made.commits
  @ differences ~step:step_name ~what:"changed answer of" ~text:read_text ~same:( = )
      ~scripted:(listed_reads (fun read -> is_computed read || is_asked read) step) ~seen:changed

(* {2 The workspace} *)

(* A Keeper row resolves its runtime, which fails when no catalog is loaded. *)
let runtime_toml =
  {|
[runtime]
default = "test_provider.test_model"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[models.test_model]
api-name = "test-model"
max-context = 8192
tools-support = true
streaming = true

[test_provider.test_model]
is-default = true
max-concurrent = 1
|}

(* The row of a manual Keeper gives one reason for its quiet; another's reason
   moves with the clock ([Keeper_status_runtime.classify_keeper_quiet_reason]).
   A member names its group. *)
let keeper_toml name =
  {|
[keeper]
activation_mode = "manual"
sandbox_profile = "docker"
sandbox_image = "base"
instructions = "Test keeper."
|}
  ^ if List.mem name group_members then Printf.sprintf "group = %S\n" lamp_group else ""

let group_toml = {|
[group]
name = "Lamps"
description = ""
instructions = ""
goals = []
|}

let cable_patch_toml =
  Printf.sprintf
    {|
[patch]
name = "Cable line"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "c-line"
from = "domain:tasks.out.task_submitted"
to = "keeper:%s.in.inbox"
wake = "carry"
when = "any"
exclude_actor = false
|}
    cable_receiver

let write_file path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out -> output_string out text)

(* A declared and running Keeper with its own Owner. *)
let start_keeper ~sw ~(config : Workspace.config) name =
  let base_path = config.base_path in
  write_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name)
    (keeper_toml name);
  let meta =
    Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ])
    |> ok (name ^ "'s meta") Fun.id
  in
  Keeper_meta_store.replace_snapshot config meta |> ok (name ^ "'s snapshot") Fun.id;
  ignore
    (Keeper_registry.For_testing.register ~base_path name meta
      : Keeper_registry.registry_entry);
  let owner =
    Keeper_owner.start ~sw ~base_path
      ~store:{ Keeper_owner.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
      ~operation_store_path:(Filename.concat base_path (name ^ "-operations.sqlite3"))
      ~session_root:(Filename.concat base_path "traces") ~now:Time_compat.now
      ~operation_runner:None ~keeper_name:name ~initial_meta:(Some meta)
    |> ok (name ^ "'s Owner") Keeper_owner.error_to_string
  in
  name, owner

(* The group and the cable, written before any Keeper starts. *)
let declare_patchbay ~base_path =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let in_root dir file = Filename.concat (Filename.concat config_root dir) file in
  write_file (in_root "groups" (lamp_group ^ ".toml")) group_toml;
  write_file (in_root "patches" "cable-line.toml") cable_patch_toml

let with_workspace ~keepers f =
  let base_path = Unix.realpath (Masc_test_deps.setup_test_workspace ()) in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path)
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let runtime_path = Filename.concat base_path "runtime.toml" in
  write_file runtime_path runtime_toml;
  Runtime.init_default ~config_path:runtime_path |> ok "the runtime catalog" Fun.id;
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None : string);
  declare_patchbay ~base_path;
  ignore
    (Keeper_approval_queue.install_persistence ~base_path
     |> ok "the Gate store" Keeper_approval_queue_result.install_error_to_string
      : Keeper_approval_queue_result.install_report);
  Eio.Switch.run @@ fun sw ->
  Server_keeper_event_queue_broadcast.install ~sw;
  Eio.Switch.on_release sw (fun () ->
      Keeper_event_queue_persistence.install_state_change_observer
        (fun ~base_path:_ ~keeper_name:_ -> ());
      Keeper_reaction_ledger.install_state_change_observer
        (fun ~base_path:_ ~keeper_name:_ _ -> ()));
  let owners = List.map (start_keeper ~sw ~config) keepers in
  f { sw; clock = Eio.Stdenv.clock env; config; owners }

let play steps =
  let changes, others =
    List.filter (fun step -> not (is_disruption step)) steps
    |> List.partition (fun step -> change_of step <> `Null)
  in
  let keepers =
    List.map (fun step -> field_text (change_of step) "keeper") changes
    |> List.sort_uniq String.compare
  in
  List.concat_map never_computed others
  @ with_workspace ~keepers (fun workspace -> List.concat_map (mismatches workspace) changes)

let test_every_change_makes_what_its_step_says () =
  check (list string) "mismatches" []
    (List.concat_map (fun (_, steps) -> play steps) (scripts ()))
