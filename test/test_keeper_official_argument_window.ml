open Alcotest
open Masc
module T = Agent_core.Types
module Host = Keeper_official_client_host
module Choice = Keeper_turn_driver_try_provider

(* History in these fixtures holds media by reference; every agent, runtime
   config and projector here reads the bytes back from this store. *)
let test_media_store = Agent_core.History.Memory_store.create ()

let stored_source ~media_type raw =
  match test_media_store.put ~media_type ~raw with
  | Ok stored -> Agent_core.Types.Stored stored
  | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))

let require = function Ok value -> value | Error detail -> fail detail
let rec remove path = match Unix.lstat path with
  | {Unix.st_kind=Unix.S_DIR;_} ->
    Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | _ -> Unix.unlink path
let with_path ?(blocked=false) body =
  let base = Filename.temp_file "official-argument-window-" "" in
  if not blocked then (Unix.unlink base; Unix.mkdir base 0o700);
  Fun.protect ~finally:(fun () -> remove base) (fun () -> body base)
let with_base body =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  with_path body

let text role value = T.make_message ~role [T.Text value]
(* Arguments several times the blob store's preview. A reference carries that
   preview, so an argument the preview holds whole is no smaller as a
   reference and stays as the model wrote it. *)
let large_argument_bytes = 4 * Tool_blob_store.preview_max
let command fill = `Assoc ["command",`String (String.make large_argument_bytes fill)]
let alpha = command 'a'
let beta = command 'b'
let exchange id input =
  [T.make_message ~role:T.Assistant [T.ToolUse {id;name="record";input}];
   T.make_message ~role:T.Tool ~tool_call_id:id
     [T.ToolResult {tool_use_id=id;content="done";outcome=T.Tool_succeeded;json=None;content_blocks=None}]]
let raw_seed = text T.User "The Librarian read this." :: (exchange "alpha" alpha @ exchange "beta" beta)
let current = command 'c'
let raw_history = raw_seed @ [text T.User "Use the earlier commands."] @ exchange "current" current
let completed_before = snd (Runtime_model_input_tail_window.annotate raw_seed)
let turn_start = Keeper_carried_front.Turn_boundary {end_atom=completed_before}
let progress = Choice.Covered {Choice.end_atom=1; working_state=None}
let measure = Host.measure_message_bytes
let size messages = List.fold_left (fun sum message -> sum+measure message) 0 messages

let reader base_path =
  let schema = Keeper_runtime_schemas_toml.artifact_read in
  Tool_bridge.agent_core_tool_of_masc_with_execution_env ~base_path
    ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Concurrent)
    ~model_projection:(fun () -> Tool_output.bounded_inline_model_projection)
    ~name:schema.name ~description:schema.description ~input_schema:schema.input_schema
    (fun _ args ->
      let execution = Keeper_artifact_read.handle ~base_path ~args in
      match execution.disposition with
      | Tool_result.Completed () -> Tool_result.make_ok ~tool_name:schema.name
          ~start_time:(Tool_timing.start ()) ?data:execution.data ()
      | Tool_result.Failed class_ -> Tool_result.make_err ~tool_name:schema.name ~class_
          ~start_time:(Tool_timing.start ()) execution.raw_output
      | Tool_result.Deferred () -> fail "the canonical reader cannot defer")
    |> Result.get_ok

let source ?(seed=Some raw_seed)
    ?(replay_prefix=Keeper_replay_prefix.unchanged) ?(turn_start=turn_start) base_path =
  Host.create_argument_source ~base_path ~keeper_name:"official-arguments"
    ~seed ~replay_prefix ~turn_start
let projection ?(history_prefix=[]) ?tools source base_path =
  let tools = match tools with None -> [reader base_path] | Some tools -> tools in
  Option.bind source (fun source -> Host.argument_projection source ~tools ~history_prefix)
(* An empty base path names no workspace, so these projections find no
   registry entry and measure every message. *)
let unregistered_base_path = ""
let project ?argument_projection ?(capacity_bytes=max_int) ?carried_front_seed
    ?(librarian_front=progress) ?on_carried_front ?on_model_input_window_observation
    ?(base_path=unregistered_base_path) messages =
  Host.start_range_projection ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "official-arguments" }) ?argument_projection
    ~capacity_bytes ~unbounded_capacity_bytes:max_int ~reserved_bytes:0
    ?carried_front_seed ~librarian_front
    ?on_carried_front ?on_model_input_window_observation
    ~turn_start ~base_path ~keeper_name:"official-arguments"
    ~runtime_id:"official.sample"
    ~finish:Result.ok messages
  |> Result.map_error Agent_core.Error.to_string |> require
let inputs messages = List.concat_map (fun (message : T.message) ->
  List.filter_map (function
    | T.ToolUse {id;input;_} -> Some (id,input)
    | T.Text _ | Thinking _ | RedactedThinking _ | ReasoningDetails _ | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ -> None)
    message.content) messages
let input id messages = match List.assoc_opt id (inputs messages) with
  | Some value -> value | None -> fail ("missing tool occurrence " ^ id)
let reference value = match Tool_output.normalized_artifact_ref_of_json value with
  | Tool_output.Decoded_normalized_artifact_ref reference -> reference
  | Tool_output.Not_normalized_artifact_ref | Invalid_normalized_artifact_ref _ -> fail "expected normalized reference"

let read_all reader reference =
  let buffer = Buffer.create reference.Tool_output.bytes in
  let rec loop offset =
    let output = match Agent_core.Tool.execute reader
      (`Assoc ["sha256",`String reference.sha256;"offset",`Int offset]) with
      | Ok output -> output | Error error -> fail error.message in
    let page = Yojson.Safe.from_string output.content in
    let open Yojson.Safe.Util in
    let content = page |> member "content" |> to_string in
    let bytes = match page |> member "encoding" |> to_string with
      | "utf-8" -> content | "base64" -> Base64.decode_exn content
      | other -> fail ("unknown page encoding " ^ other) in
    Buffer.add_string buffer bytes;
    if page |> member "eof" |> to_bool then Buffer.contents buffer
    else loop (page |> member "next_offset" |> to_int) in
  loop 0

let test_actual_codec_and_reader_preserve_json_and_current_arguments () = with_base @@ fun base ->
  let snapshot = List.map Agent_core.Checkpoint.message_to_json raw_history in
  let argument_projection = projection (source base) base in
  let sent = project ?argument_projection raw_history in
  let alpha_ref = reference (input "alpha" sent) in
  check string "JSON MIME" "application/json" alpha_ref.mime;
  check string "actual canonical reader reconstructs the exact JSON bytes"
    (Yojson.Safe.to_string alpha) (read_all (reader base) alpha_ref);
  check bool "the current turn remains verbatim" true (input "current" sent=current);
  check bool "canonical source is unchanged" true
    (List.map Agent_core.Checkpoint.message_to_json raw_history=snapshot);
  let encoded = List.find_map (fun (message : T.message) ->
    if List.mem_assoc "alpha" (inputs [message]) then Some (Host.encode_history_message message) else None) sent in
  let encoded = match encoded with Some bytes -> Yojson.Safe.from_string bytes | None -> fail "no encoded call" in
  let blocks = Yojson.Safe.Util.(encoded |> member "message" |> member "content_blocks" |> to_list) in
  check bool "actual official codec carries the same normalized JSON" true
    (List.exists (fun block -> Yojson.Safe.Util.member "input" block=input "alpha" sent) blocks)

let accepted_seed messages first_atom =
  let digest = match Runtime_model_input_tail_window.atom_opening_digest messages first_atom with
    | Some digest -> digest | None -> fail "seed opener missing" in
  {Keeper_carried_front.first_atom;front=Model_input_front.At_atom digest;
   source=Keeper_carried_front.Turn_record {turn=1}}
let test_seed_witness_uses_raw_source_and_dropped_arguments_are_not_written () = with_base @@ fun base ->
  let seed = accepted_seed raw_history 2 and reads = ref 0 and fronts = ref [] in
  let carried_front_seed ~runtime_id:_ = incr reads; {Keeper_carried_front.no_seed_read with seed=Some seed} in
  let sent = project ?argument_projection:(projection (source base) base) ~carried_front_seed
    ~librarian_front:Choice.No_read_end
    ~on_carried_front:(fun front ~transmitted_bytes:_ ~sends_from:_ -> fronts:=front::!fronts)
    raw_history in
  check int "one authority read across select and recut" 1 !reads;
  check bool "the raw opener still admits its carried front" true
    (match !fronts with [Host.Carried_seed _] -> true
     | [] | _::_::_ | [Host.Lane_cut | Host.Turn_start | Host.Turn_start_unknown _ | Host.Past_refused_start _ | Host.Covered_with_working_state _ | Host.Covered _ | Host.Past_librarian_point _] -> false);
  ignore (reference (input "beta" sent));
  check bool "discarded alpha is absent" false (List.mem_assoc "alpha" (inputs sent));
  let store = Tool_blob_store.create ~base_path:base in
  let digest = Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string alpha))) in
  match Tool_blob_store.fetch store ~sha256:digest with
  | Ok None -> () | Ok (Some _) -> fail "discarded argument was written" | Error error -> fail (Tool_blob_store.fetch_error_to_string error)

let test_declared_pinned_prefix_and_media_replay_keep_occurrence_coordinates () = with_base @@ fun base ->
  let image = T.Image {media_type="image/png";source=(stored_source ~media_type:"image/png" "fixture")} in
  let canonical = T.make_message ~role:T.User [T.Text "The Librarian read this.";image] :: List.tl raw_seed in
  let replay_prefix = Keeper_replay_prefix.media_degraded ~canonical_prefix:canonical ~dispatch_prefix:raw_seed in
  let prefix = [text T.System "Caller-owned task reference."] in
  let argument_projection = projection ~history_prefix:prefix
    (source ~seed:(Some canonical) ~replay_prefix base) base in
  let sent = project ?argument_projection (prefix @ raw_history) in
  ignore (reference (input "alpha" sent));
  check bool "prefix is retained byte-for-byte" true (List.exists (T.Message_value.equal (List.hd prefix)) sent);
  let replacement = [text T.System "Different reference."] @ raw_history in
  let sent = project ?argument_projection replacement in
  check bool "a different declared prefix cannot reuse shifted slots" true (input "alpha" sent=alpha)

let test_absent_authority_surface_and_open_seed_leave_arguments_verbatim () = with_base @@ fun base ->
  let cases =
    [source ~seed:None base;
     source ~turn_start:(Keeper_carried_front.Turn_boundary_unknown {reason="unreadable fixture"}) base] in
  List.iter (fun source ->
    let sent = project ?argument_projection:(projection source base) raw_history in
    check bool "missing authority keeps alpha" true (input "alpha" sent=alpha)) cases;
  let sent = project ?argument_projection:(projection ~tools:[] (source base) base) raw_history in
  check bool "no actual reader keeps alpha" true (input "alpha" sent=alpha);
  let open_seed = List.take 2 raw_seed in
  let sent = project ?argument_projection:(projection (source ~seed:(Some open_seed) base) base) raw_history in
  check bool "a synthesized later closer cannot authorize alpha" true (input "alpha" sent=alpha);
  check bool "eligibility setup made no blob directory" false
    (Sys.file_exists (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path:base)))

let test_storage_failure_restores_raw_and_recuts_to_actual_capacity () = with_base @@ fun good_base ->
  let good = project ?argument_projection:(projection (source good_base) good_base) raw_history in
  let capacity_bytes = size good in
  with_path ~blocked:true @@ fun failed_base ->
  let argument_projection = projection (source failed_base) failed_base in
  let unbounded = project ?argument_projection raw_history in
  check bool "failure restores exact alpha" true (input "alpha" unbounded=alpha);
  let bounded = project ?argument_projection ~capacity_bytes raw_history in
  check bool "failed raw bytes are measured, not placeholders" true (size bounded<=capacity_bytes);
  check bool "failure emits no invented reference" true (List.for_all (fun (_,input) ->
    match Tool_output.normalized_artifact_ref_of_json input with
    | Tool_output.Not_normalized_artifact_ref -> true
    | Tool_output.Invalid_normalized_artifact_ref _ | Decoded_normalized_artifact_ref _ -> false) (inputs bounded))

(* The writer read alpha's whole exchange, so the read end is where beta's
   opens. Its working state is as large as alpha's command: beside beta's
   raw command it does not fit a capacity the stored arguments fit. *)
let summarized =
  Choice.Covered
    { Choice.end_atom = snd (Runtime_model_input_tail_window.annotate (List.take 3 raw_seed))
    ; working_state = Some (String.make (String.length (Yojson.Safe.to_string alpha)) 's') }

let test_failed_materialization_repeats_summary_choice_without_displacing_atoms () = with_base @@ fun good_base ->
  let librarian_front = summarized in
  let good = project ?argument_projection:(projection (source good_base) good_base) ~librarian_front raw_history in
  let capacity_bytes = size good in
  with_path ~blocked:true @@ fun failed_base ->
  let sent = project ?argument_projection:(projection (source failed_base) failed_base)
    ~librarian_front ~capacity_bytes raw_history in
  let has_state messages = List.exists Runtime_model_input_tail_window.is_working_state messages in
  check bool "a fitting state was present before failure" true (has_state good);
  check bool "failed large raw arguments must not be displaced by the state" false (has_state sent);
  check bool "actual final capacity is respected" true (size sent<=capacity_bytes);
  check bool "position-only keeps a raw command the state would evict" true (List.mem_assoc "beta" (inputs sent));
  check bool "the retained command is its exact original JSON" true (input "beta" sent=beta)

let test_zero_history_floor_does_not_write_dropped_slots () = with_base @@ fun base ->
  let _, atom_count = Runtime_model_input_tail_window.annotate raw_history in
  let floor, capacity_bytes = Runtime_model_input_tail_window.project_from_atom
    ~allow_empty_history:true ~measure_message_bytes:measure ~first_atom:atom_count raw_history in
  let observed = ref None and reported = ref None in
  let sent = project ?argument_projection:(projection (source base) base) ~capacity_bytes
    ~on_model_input_window_observation:(fun observation -> observed := Some observation)
    ~on_carried_front:(fun front ~transmitted_bytes:_ ~sends_from ->
      reported := Some (front, sends_from))
    raw_history in
  check (list string) "the floor carries exactly its omission"
    (List.map Host.encode_history_message floor.messages)
    (List.map Host.encode_history_message sent);
  (* The floor still goes out, so its start is reported: past every message
     of the history, all of which open or join an atom. *)
  (match !reported with
   | Some (Host.Lane_cut, sends_from) ->
     check int "the floor's request starts past the whole history" (List.length raw_history)
       sends_from
   | Some _ -> fail "the floor names a front other than the lane's own cut"
   | None -> fail "the floor reported no front");
  (* The synthetic User preamble explains omitted history; it is not a
     durable source atom. The observation uses the source's coordinates. *)
  (match !observed with
   | None -> fail "the empty floor did not publish its window"
   | Some observation ->
     check int "the explicit capacity floor carries no durable atom" 0 observation.transmitted_atoms;
     check int "the floor retains the source denominator" atom_count observation.total_atoms;
     match observation.model_input_front with
     | Model_input_front.After_history digest ->
       check (option string) "the floor witnesses the exact end of the raw source"
         (Runtime_model_input_tail_window.atom_opening_digest raw_history (atom_count-1)) (Some digest)
     | Model_input_front.At_atom _ | Empty_history -> fail "the floor lost its raw history end");
  check bool "dropped slots caused no writes" false
    (Sys.file_exists (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path:base)))

(* A new session's seed carries a finished turn's results the way the Agent
   Core request does: a marker from the same floor, the current turn verbatim. *)
let result_exchange id bytes =
  [T.make_message ~role:T.Assistant
     [T.ToolUse {id;name="record";input=`Assoc ["command",`String id]}];
   T.make_message ~role:T.Tool ~tool_call_id:id
     [T.ToolResult {tool_use_id=id;content=String.make bytes 'r';outcome=T.Tool_succeeded;
                    json=None;content_blocks=None}]]
let result_body id messages =
  match List.find_map (fun (message : T.message) ->
    List.find_map (function
      | T.ToolResult {tool_use_id;content;_} when String.equal tool_use_id id -> Some content
      | T.ToolResult _ | T.Text _ | Thinking _ | RedactedThinking _ | ReasoningDetails _
      | ToolUse _ | ToolReference _ | Image _ | Document _ | Audio _ -> None)
      message.content) messages with
  | Some content -> content
  | None -> fail ("missing tool result " ^ id)
let is_marker body = match Tool_output.decode_from_agent_core body with
  | Tool_output.Decoded _ -> true
  | Tool_output.Not_marker | Tool_output.Invalid_marker _ -> false

let test_finished_turn_results_leave_as_markers_from_the_floor () = with_base @@ fun base ->
  let floor = Choice.aged_result_min_bytes in
  let seed = text T.User "The Librarian read this."
             :: (result_exchange "below" (floor-1) @ result_exchange "at" floor) in
  let history = seed @ [text T.User "Go on."] @ result_exchange "now" (floor*2) in
  let completed_before = snd (Runtime_model_input_tail_window.annotate seed) in
  let turn_start = Keeper_carried_front.Turn_boundary {end_atom=completed_before} in
  let project_with ?(seed = seed) ?(history = history) ?(turn_start = turn_start) tools =
    let argument_projection =
      projection ?tools (source ~seed:(Some seed) ~turn_start base) base in
    Host.start_range_projection
      ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "official-results" })
      ?argument_projection
      ~capacity_bytes:max_int ~unbounded_capacity_bytes:max_int ~reserved_bytes:0
      ~librarian_front:progress
      ~turn_start ~base_path:unregistered_base_path ~keeper_name:"official-results"
      ~runtime_id:"official.sample"
      ~finish:Result.ok history
    |> Result.map_error Agent_core.Error.to_string |> require in
  let sent = project_with None in
  check bool "a finished result at the floor leaves as a marker" true
    (is_marker (result_body "at" sent));
  check string "a finished result below the floor stays verbatim"
    (String.make (floor-1) 'r') (result_body "below" sent);
  check string "the current turn's result stays verbatim"
    (String.make (floor*2) 'r') (result_body "now" sent);
  let without_reader = project_with (Some []) in
  check string "without a reader the finished result stays verbatim"
    (String.make floor 'r') (result_body "at" without_reader);
  (* The boundary is an index into the raw seed; a seed whose history is not
     this request's vouches for no index in it. *)
  let unbound = project_with ~seed:(text T.User "Another history." :: List.tl seed) None in
  check string "a seed that does not bind leaves the finished result verbatim"
    (String.make floor 'r') (result_body "at" unbound);
  (* A call left unanswered mid-history stays open in the raw seed, and
     admission closes it in the history the request carries. The closing
     result opens no atom, so the turn boundary still names the same atoms
     and the finished result after it leaves as a marker, as it does on the
     Agent Core lane. *)
  let lost = T.make_message ~role:T.Assistant
      [T.ToolUse {id="lost";name="record";input=`Assoc ["command",`String "lost"]}] in
  let open_seed = text T.User "The Librarian read this." :: lost
                  :: text T.User "Continue." :: result_exchange "at" floor in
  let admitted = match Keeper_transcript_unit.close_open_cycles open_seed with
    | Ok {messages; closed_tool_use_ids=["lost"]} -> messages
    | Ok _ -> fail "admission must close exactly the lost call"
    | Error error -> fail (Keeper_transcript_unit.show_structural_error error) in
  let end_atom = snd (Runtime_model_input_tail_window.annotate open_seed) in
  let closed_mid_history =
    project_with ~seed:open_seed
      ~history:(admitted @ [text T.User "Go on."] @ result_exchange "now" (floor*2))
      ~turn_start:(Keeper_carried_front.Turn_boundary {end_atom}) None in
  check int "the closing result opens no atom" end_atom
    (snd (Runtime_model_input_tail_window.annotate admitted));
  check bool "a finished result after a call admission closed leaves as a marker" true
    (is_marker (result_body "at" closed_mid_history));
  check string "the current turn's result after it stays verbatim"
    (String.make (floor*2) 'r') (result_body "now" closed_mid_history);
  check bool "with no finished turn there is no source to plan from" true
    (Option.is_none
       (source ~seed:(Some seed) ~turn_start:(Keeper_carried_front.Turn_boundary {end_atom=0}) base))

let test_completion_review_preserves_the_full_evidence_without_history_reads () =
  with_base @@ fun base ->
  let attachment = T.make_message ~role:T.User
      [T.Text "Review the attached original evidence."
      ; T.Image { media_type = "image/png"; source = (stored_source ~media_type:"image/png" "original-image-bytes") }]
  in
  let evidence = raw_history @ [attachment] in
  let original = List.map Agent_core.Checkpoint.message_to_json evidence in
  let argument_projection = match projection (source base) base with
    | Some projection -> projection
    | None -> fail "the fixture must offer an eligible argument demotion plan"
  in
  let late_seed = accepted_seed evidence 2 in
  List.iter (fun boundary ->
    let seed_reads = ref 0 in
    let windows = ref 0 and carried_fronts = ref 0 in
    let sent = Host.start_range_projection
        ~input_source:Masc.Keeper_request_source.Completion_review ~argument_projection
        ~capacity_bytes:1 ~unbounded_capacity_bytes:max_int ~reserved_bytes:0
        ~carried_front_seed:(fun ~runtime_id:_ -> incr seed_reads;
          { Keeper_carried_front.no_seed_read with seed = Some late_seed })
        ~librarian_front:summarized
        ~on_model_input_window_observation:(fun _ -> incr windows)
        ~on_carried_front:(fun _ ~transmitted_bytes:_ ~sends_from:_ -> incr carried_fronts)
        ~turn_start:boundary ~base_path:unregistered_base_path
        ~keeper_name:"completion-evidence-fixture"
        ~runtime_id:"official.sample" ~finish:Result.ok evidence
      |> Result.map_error Agent_core.Error.to_string |> require
    in
    check bool "all evidence, attachment and paired tool messages remain exact" true
      (List.map Agent_core.Checkpoint.message_to_json sent = original);
    check bool "large closed arguments stay inline as their original JSON" true
      (input "alpha" sent = alpha && input "beta" sent = beta && input "current" sent = current);
    check int "no durable Keeper seed read" 0 !seed_reads;
    check int "no history-window projection callback" 0 !windows;
    check int "no carried-history projection callback" 0 !carried_fronts;
    check bool "argument demotion wrote no artifact" false
      (Sys.file_exists (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path:base))))
    [ turn_start
    ; Keeper_carried_front.Turn_boundary_unknown { reason = "no Keeper boundary owns completion evidence" }
    ]

(* A Start projection of a registered Keeper measures through that Keeper's
   registry entry ([Keeper_registry.message_sizes]), so the entry's sizes
   owner holds what the projection measured, and the process budget holds
   their charges until the registration ends. *)
let test_a_registered_keeper_keeps_its_start_measurements () = with_base @@ fun base ->
  let keeper_name = "official-arguments" in
  Keeper_registry.For_testing.clear ();
  Fun.protect ~finally:Keeper_registry.For_testing.clear @@ fun () ->
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ ("name", `String keeper_name)
        ; ("trace_id", `String ("trace-" ^ keeper_name))
        ; ("activation_mode", `String "manual")
        ])
    |> require
  in
  let (_ : Keeper_registry.registry_entry) =
    Keeper_registry.For_testing.register ~base_path:base keeper_name meta
  in
  let owner =
    match Keeper_registry.message_sizes ~base_path:base keeper_name with
    | Some owner -> owner
    | None -> fail "the registered Keeper has no sizes owner"
  in
  let held () = Obj.reachable_words (Obj.repr owner) in
  let reserved () =
    Keeper_message_measurement_memo.reserved_bytes Keeper_message_measurement_memo.process_budget
  in
  let empty = held () and unreserved = reserved () in
  (* With unbounded capacity and no argument plan, the projection measures
     only what it sends, when it reports the carried front. *)
  let (_ : T.message list) =
    project ~base_path:base ~on_carried_front:(fun _ ~transmitted_bytes:_ ~sends_from:_ -> ())
      raw_history
  in
  check bool "the Keeper's sizes owner holds the measurements" true (held () > empty);
  check bool "the process budget holds their charges" true (reserved () > unreserved);
  Keeper_registry.For_testing.unregister ~base_path:base keeper_name;
  check int "the charges come back when the registration ends" unreserved (reserved ())

let () = Alcotest.run "official argument window"
  ["source and transport",
    [test_case "completion evidence bypasses history projection" `Quick test_completion_review_preserves_the_full_evidence_without_history_reads;
     test_case "actual codec/reader and current turn" `Quick test_actual_codec_and_reader_preserve_json_and_current_arguments;
     test_case "raw seed witness and retained-only writes" `Quick test_seed_witness_uses_raw_source_and_dropped_arguments_are_not_written;
     test_case "pinned prefix and media replay" `Quick test_declared_pinned_prefix_and_media_replay_keep_occurrence_coordinates;
     test_case "authority/reader/open seed" `Quick test_absent_authority_surface_and_open_seed_leave_arguments_verbatim;
     test_case "storage failure and capacity" `Quick test_storage_failure_restores_raw_and_recuts_to_actual_capacity;
     test_case "storage failure repeats summary choice" `Quick test_failed_materialization_repeats_summary_choice_without_displacing_atoms;
     test_case "zero-history floor" `Quick test_zero_history_floor_does_not_write_dropped_slots;
     test_case "finished-turn results leave as markers" `Quick test_finished_turn_results_leave_as_markers_from_the_floor;
     test_case "a registered Keeper keeps its Start measurements" `Quick test_a_registered_keeper_keeps_its_start_measurements]]
