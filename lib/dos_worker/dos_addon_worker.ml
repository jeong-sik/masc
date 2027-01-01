module S = Mcp_protocol.Mcp_types
module Observation = Machine_worker_observation.Make (Dos_lane)
module Server = Mcp_protocol_eio.Server
module Controller = Machine_controller_contract
module Pad = Machine_pad_laws

let response ?(extra_content = []) result : S.tool_result =
  { content = S.TextContent {type_="text";text=Tool_result.message result;annotations=None} :: extra_content
  ; is_error = Some (Tool_result.is_failed result)
  ; structured_content = Some (Tool_result.data result)
  ; _meta = Lane_addon_tool_result.metadata result }

let png_content png =
  S.ImageContent {type_="image"; data=Base64.encode_string png; mime_type="image/png"; annotations=None}

(* The calls that move the machine by input can answer with the screen they
   leave ([include_frame=true]), so a caller that reads the frame after every
   input does not spend a second call, and a model request, on it. Off unless
   asked: an input that no read follows adds no PNG to the caller's context.
   [masc_dos_screen] has its own [include_frame], on by default. *)
let frame_after_input arguments tool =
  let include_frame = Tool_defaults.read Tool_args.get_bool arguments in
  match tool with
  | Controller.Dos_step -> include_frame Tool_defaults.Masc_dos_step.include_frame
  | Controller.Dos_press -> include_frame Tool_defaults.Masc_dos_press.include_frame
  | Controller.Dos_click -> include_frame Tool_defaults.Masc_dos_click.include_frame
  | Controller.Dos_type -> include_frame Tool_defaults.Masc_dos_type.include_frame
  | Controller.Dos_load | Controller.Dos_eject | Controller.Dos_pass | Controller.Dos_meta
  | Controller.Dos_inventory | Controller.Dos_screen | Controller.Dos_peek | Controller.Dos_save
  | Controller.Dos_delete | Controller.Dos_restore -> false

(* A save or a delete changes the workspace's slots and goes on the activity
   feed under its caller's name, so like a controller call it needs a named
   caller. *)
let writes_slots = function
  | Controller.Dos_save | Controller.Dos_delete -> true
  | Controller.Dos_load | Controller.Dos_eject | Controller.Dos_pass | Controller.Dos_meta
  | Controller.Dos_inventory | Controller.Dos_screen | Controller.Dos_step | Controller.Dos_press
  | Controller.Dos_click | Controller.Dos_type | Controller.Dos_peek | Controller.Dos_restore ->
    false

let json_response = Machine_worker_observation.json_response

(* The one place an exception that escaped a handler stops. The MCP server
   loop does not catch handler exceptions, and the worker is the process that
   holds the machine, so an exception left to run its course ends the worker
   and the machine with it. The container's log driver is [none], so the
   exception and its backtrace ride in the result: they are the only record.

   The exception says nothing about whether the call moved the machine, so its
   caller is told that it may have, unless the call only reads. Cancellation is
   not a failure of the call and goes on unwinding. *)
let failed_by_exception ~tool_name ~can ~start_time exn : Tool_result.result =
  let backtrace = Printexc.get_backtrace () in
  let described = Printexc.to_string exn in
  let ending = Pad.ending_of can Pad.Broke_off in
  let machine =
    match ending with
    | Pad.Nothing_happened -> "this call only reads, so the machine is as it was."
    | Pad.Ran ->
      "the machine may have moved: read masc_dos_screen before sending more input."
  in
  let data =
    `Assoc
      (("exception", `String described)
       :: (if backtrace = "" then [] else [ ("backtrace", `String backtrace) ]))
  in
  Tool_result.make_err ~tool_name ~class_:Tool_result.Runtime_failure ~start_time
    ~effect_disposition:(Lane_addon_tool_result.effect_told ending) ~data
    (Printf.sprintf "%s raised %s inside the DOS worker. The worker is still running and %s"
       tool_name described machine)
;;

let contained ~tool_name ~can f =
  let start_time = Tool_timing.start () in
  match f () with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn -> Ok (response (failed_by_exception ~tool_name ~can ~start_time exn))
;;

let guarded name ~can ?description ?input_schema handler server =
  Server.tool name ?description ?input_schema
    (fun context tool_name arguments ->
      contained ~tool_name:name ~can (fun () -> handler context tool_name arguments))
    server

let schemas () = List.map (fun tool ->
  match Tool_definition_embedded.find (Controller.dos_tool_name tool) with
  | Ok definition -> tool, definition.Tool_definition_toml.schema
  | Error message -> invalid_arg message) Controller.all_of_dos_tool

(* One classification gives both answers: MCP [readOnlyHint] for any client,
   and the observation effect the host reads on the private effect port before
   it skips the observation that otherwise follows a call. A seat that polls
   the screen then does not copy a frame each time. *)
let declarations tool = match Controller.tool_effect tool with
  | Controller.Reads_only -> true, Lane_addon_call_context.Reads_only
  | Controller.Changes_state -> false, Lane_addon_call_context.May_change

let definition tool (schema : Masc_domain.tool_schema) =
  match S.tool_of_yojson (`Assoc ["name", `String schema.name;
    "description", `String schema.description; "inputSchema", schema.input_schema]) with
  | Error message -> invalid_arg message
  | Ok listed ->
      let read_only, _ = declarations tool in
      {listed with S.annotations = Some {S.title = None; read_only_hint = Some read_only;
        destructive_hint = None; idempotent_hint = None; open_world_hint = None}}

let create ?(capture_sound = true) ~base_path ~max_reply_bytes ~slot_cap () =
  (* No reply carries more samples than this, so the machine keeps no more
     waiting for one, whoever observes it and however rarely. When sound
     capture is disabled, keep zero samples so pending PCM is discarded
     instead of accumulating unboundedly. *)
  Dos_lane.install_sound_keep
    (Some (if capture_sound then Machine_worker_observation.most_samples ~max_reply_bytes else 0));
  let history = Machine_input_history.create ~encode:Dos_lane.entry_json () in
  let events = ref [] in
  let module Machine = Dos_machine_tools.Make (struct
    let relay ~author content =
      events := `Assoc ["author", `String author; "content", `String content] :: !events
    let parse_controller value =
      Validation.Id_shape.parse value |> Result.map (fun _ -> value)
  end) in
  (* Before the first call: a worker that replaces another one, after a server
     restart or an image upgrade, picks the game up from its autosave instead
     of leaving every guest a no_machine refusal that only a controller holder
     can answer. The outcome is on the lane's activity feed. *)
  ignore (Machine.resume_autosave ~base_path : Dos_lane.resume);
  let mutex = Eio.Mutex.create () in
  let holder () =
    match Machine.off_domain Dos_lane.screen with
    | Ok observation -> Ok observation.Dos_lane.controller
    | Error Dos_lane.No_machine -> Ok None
    | Error
        (( Dos_lane.Activity_disabled
         | Dos_lane.Activity_unobserved
         | Dos_lane.Invalid_request _
         | Dos_lane.Unreadable _
         | Dos_lane.Held_by _
         | Dos_lane.Guest_fault _
         | Dos_lane.Mark_gone _
         | Dos_lane.Unsaveable _
         | Dos_lane.Checkpoint_refused _
         | Dos_lane.Other_program _
         | Dos_lane.Would_discard_previous_autosave _ | Dos_lane.No_room _ ) as error) -> Error (Dos_lane.error_to_string error) in
  let objection : Pad.objection -> string = function
    | Nobody_named -> "DOS controller calls require a verified named host principal"
    | No_word -> "DOS controller operations require host admission"
    | Pad_unread message | Recipient_unread message -> message
    | Pad_moved -> "DOS controller changed since host admission"
    | Recipient_differs -> "DOS handoff target differs from host admission"
    | Word_contradicts_itself -> "invalid DOS controller release admission" in
  let look () = match holder () with
    | Ok holder -> Pad.Seen holder
    | Error message -> Pad.Unseen message in
  (* The departed holder whose controller was freed for this call. *)
  let admit ~caller ~ask (call : Lane_addon_call_context.t) =
    match Pad.recheck caller ask call.controller look with
    | Pad.Stop why -> Error (objection why)
    | Pad.Go -> Ok None
    | Pad.Free_first holder ->
        (match Machine.off_domain (fun () -> Dos_lane.release_left ~holder ~announce:ignore) with
         | Ok true -> Ok (Some holder)
         | Ok false -> Error "DOS controller changed before release"
         | Error error -> Error (Dos_lane.error_to_string error)) in
  let authorize ~tool (call : Lane_addon_call_context.t) =
    let open Result.Syntax in
    let* caller = match call.principal with
      | Keeper name | Authenticated_agent name | Host_actor name ->
          Validation.Id_shape.parse name |> Result.map (fun _ -> Some name)
      | Operator | Anonymous -> Ok None in
    let* freed = match Controller.controller_need tool call.arguments with
      | Controller.Takes_controller -> admit ~caller ~ask:Pad.Play call
      | Controller.Hands_controller ->
          admit ~caller ~ask:(Controller.asked_pass (Machine.pass_target call.arguments)) call
      | Controller.No_controller -> Ok None in
    let* actor = match caller with
      | Some name -> Ok name
      | None when writes_slots tool ->
          Error "DOS saves and deletes require a verified named host principal"
      | None -> Ok (Lane_addon_call_context.actor_label call.principal) in
    Ok (actor, freed) in
  (* The input has already moved the machine when this runs, so a frame that
     cannot be captured is said in the answer and does not turn the call into a
     failure: the caller would repeat an input that landed. That answer keeps
     [frame_ascii], the only view of the screen it has. *)
  let answer_with_frame result =
    let missing reason = response result ~extra_content:[S.TextContent {type_="text"; annotations=None;
      text="include_frame: the input was applied and the frame is missing (" ^ reason
        ^ "). Read it with masc_dos_screen."}] in
    match Machine.capture_png () with
    | Ok {png; _} -> response ~extra_content:[png_content png] (Machine.beside_picture result)
    | Error (Machine.Lane error) -> missing (Dos_lane.error_to_string error)
    | Error (Machine.Encode message) -> missing message
    | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
    | exception exn -> missing (Printexc.to_string exn) in
  (* A departed holder's controller is freed before the call runs. The answer of
     a call that worked shows who holds it now; one that failed has to say it. *)
  let tell_of_release freed (result : Tool_result.result) = match freed, result with
    | Some holder, Tool_result.Failed failure ->
        Tool_result.Failed {failure with message = failure.message ^ "; " ^ holder
          ^ " had left, so the DOS controller was freed for this call; masc_dos_screen shows \
             who holds it now"}
    | Some _, (Tool_result.Completed _ | Tool_result.Deferred _)
    | None, (Tool_result.Completed _ | Tool_result.Deferred _ | Tool_result.Failed _) -> result in
  let invoke ~freed ~actor ~tool ~arguments =
    let result = tell_of_release freed
      (Machine.dispatch ~base_path ~slot_cap ~agent:actor ~tool ~arguments) in
    match result with
    | Tool_result.Completed _ when frame_after_input arguments tool ->
        answer_with_frame result
    | Tool_result.Completed _ | Tool_result.Deferred _ | Tool_result.Failed _ -> response result in
  let screen ~arguments () =
    let tool_name = Controller.dos_tool_name Controller.Dos_screen
    and start_time = Tool_timing.start () in
    let failure error result =
      let answer = response result in
      let fields = match answer.S._meta with Some (`Assoc fields) -> fields | None | Some _ -> [] in
      {answer with S._meta = Some (`Assoc (Controller.screen_error_meta_field error :: fields))} in
    let ints = if Tool_defaults.read Tool_args.get_bool arguments Tool_defaults.Masc_dos_screen.include_ints then [Machine.int_trail_field ()] else [] in
    let lane_failure = function
      | Dos_lane.No_machine ->
          failure Controller.Screen_no_machine
            (Machine.of_lane ~base_path ~tool_name ~start_time ~extra:ints (Error Dos_lane.No_machine))
      | ( Dos_lane.Activity_disabled
        | Dos_lane.Activity_unobserved
        | Dos_lane.Invalid_request _
        | Dos_lane.Unreadable _
        | Dos_lane.Held_by _
        | Dos_lane.Guest_fault _
        | Dos_lane.Mark_gone _
        | Dos_lane.Unsaveable _
        | Dos_lane.Checkpoint_refused _
        | Dos_lane.Other_program _
        | Dos_lane.Would_discard_previous_autosave _ | Dos_lane.No_room _ ) as error ->
          failure Controller.Screen_capture_failed (Machine.of_lane ~base_path ~tool_name ~start_time (Error error)) in
    let pad observation = if not (Tool_defaults.read Tool_args.get_bool arguments Tool_defaults.Masc_dos_screen.include_pad) then [] else
      let value = match observation.Dos_lane.saves_name with
        | None -> `Assoc ["kind", `String "no_machine"]
        | Some saves_name ->
            match Machine.off_domain (fun () -> Dos_pad.load ~base_path ~saves_name) with
            | Ok (Some (source, layout)) -> `Assoc ["kind", `String "ready";
                "layout", Machine_pad_layout.to_json ~saves_name ~source layout]
            | Ok None -> `Assoc ["kind", `String "missing"; "saves_name", `String saves_name]
            | Error message -> `Assoc ["kind", `String "invalid"; "message", `String message] in
      ["pad", value] in
    (* [include_frame=false]: the invite list and the pad read need only the
       controller or the pad, so they skip the frame capture and PNG encode. *)
    if not (Tool_defaults.read Tool_args.get_bool arguments Tool_defaults.Masc_dos_screen.include_frame) then
      match Machine.off_domain Dos_lane.screen with
      | Error error -> lane_failure error
      | Ok observation ->
          response (Machine.of_lane ~base_path ~tool_name ~start_time
            ~extra:([Machine.core_field] @ pad observation @ Machine.asked_files arguments observation @ ints)
            (Ok observation))
    else
    match Machine.capture_png () with
    | Error (Machine.Lane error) -> lane_failure error
    | Error (Machine.Encode message) ->
        failure Controller.Screen_encode_failed (Machine.image_capture_failed ~tool_name ~start_time message)
    | Ok {observation; width; height; png} ->
        response ~extra_content:[png_content png]
          (Machine.of_lane ~with_picture:true ~base_path ~tool_name ~start_time
            ~extra:(Machine.png_fields ~width ~height ~png @ [Machine.core_field] @ pad observation
              @ Machine.asked_files arguments observation @ ints) (Ok observation)) in
  let schemas = schemas () in
  let server = Server.create ~name:"masc-dos-addon" ~version:Build_version.current () in
  let server = List.fold_left (fun server (tool, (schema : Masc_domain.tool_schema)) ->
    Server.add_tool (definition tool schema) (fun _context _name _arguments ->
      Ok (response (Tool_result.make_err ~tool_name:schema.name ~start_time:(Tool_timing.start ())
        ~class_:Tool_result.Policy_rejection ~effect_disposition:Tool_result.Proven_pre_effect
        "Machine calls require the host caller-context control port"))) server) server schemas in
  let server = guarded Controller.release_tool ~can:Controller.Changes_state
    ~description:"Release only the named controller under the owning host's lifecycle authority."
    ~input_schema:Lane_addon_call_context.input_schema
    (fun _context _name arguments -> Eio.Mutex.use_ro mutex (fun () ->
      let open Result.Syntax in
      let* call = Lane_addon_call_context.of_json (Option.value ~default:`Null arguments) in
      let* () = if call.tool = Controller.release_tool && call.arguments = `Assoc [] then Ok ()
        else Error "invalid controller-release envelope" in
      let* _by = match call.principal with
        | Keeper name | Authenticated_agent name | Host_actor name ->
            Validation.Id_shape.parse name |> Result.map (fun _ -> name)
        | Operator | Anonymous -> Error "controller release requires a named host principal" in
      let* holder, _reason = match call.controller with
        | Some {observed_holder=Some holder;release=Some reason;handoff_target=None} -> Ok (holder,reason)
        | _ -> Error "controller release requires a named holder and departure reason" in
      events := [];
      let released = Machine.off_domain (fun () -> Dos_lane.release_left ~holder ~announce:ignore) in
      Machine.flush_announcements ();
      let answer = match released with
        | Ok released -> json_response (`Assoc ["released", `Bool released])
        | Error Dos_lane.No_machine -> json_response (`Assoc ["released", `Bool false])
        | Error
            (( Dos_lane.Activity_disabled
             | Dos_lane.Activity_unobserved
             | Dos_lane.Invalid_request _
             | Dos_lane.Unreadable _
             | Dos_lane.Held_by _
             | Dos_lane.Guest_fault _
             | Dos_lane.Mark_gone _
             | Dos_lane.Unsaveable _
             | Dos_lane.Checkpoint_refused _
             | Dos_lane.Other_program _
         | Dos_lane.Would_discard_previous_autosave _ | Dos_lane.No_room _ ) as error) -> response (Machine.reject ~tool_name:Controller.release_tool
            ~start_time:(Tool_timing.start ()) (Dos_lane.error_to_string error)) in
      Ok {answer with S._meta=Some (`Assoc ["io.github.jeong-sik/masc.machine.events",
        `List (List.rev !events)])})) server in
  let server = guarded Controller.snapshot_tool ~can:Controller.Reads_only
    ~description:"Read the current controller for host credential admission."
    ~input_schema:(`Assoc ["type", `String "object"; "additionalProperties", `Bool false])
    (fun _context _name _arguments -> Eio.Mutex.use_ro mutex (fun () ->
      Result.map (fun holder -> json_response (`Assoc ["holder",
        (match holder with None -> `Null | Some name -> `String name)])) (holder ()))) server in
  let server = guarded Lane_addon_call_context.tool_name ~can:Controller.Changes_state
    ~description:"Execute a machine tool with verified host identity and controller admission."
    ~input_schema:Lane_addon_call_context.input_schema
    (fun _context _name arguments -> Eio.Mutex.use_ro mutex (fun () ->
      let open Result.Syntax in
      let* call = Lane_addon_call_context.of_json (Option.value ~default:`Null arguments) in
      let* tool, schema =
        match Option.bind (Controller.dos_tool_of_name call.tool) (fun tool ->
          Option.map (fun schema -> tool, schema) (List.assoc_opt tool schemas)) with
        | Some found -> Ok found | None -> Error "Unknown exported machine tool" in
      let validation = Tool_timing.start () in
      match Tool_input_contract.check_arguments ~contract:Tool_input_contract.Host_tool ~schema:schema.input_schema
        ~name:schema.name ~args:call.arguments with
      | Error error -> Ok (response (Tool_input_contract.rejection_result ~start_time:validation error))
      | Ok (arguments, _) ->
          events := [];
          let start_time = Tool_timing.start () in
          let flush_events = ref false in
          let freed = ref None in
          (* Only a directed handoff queues a Board event for the next
             player. External MCP dispatch exposes ordinary tool outcomes as
             Patchbay signals. Read-only and unauthorized calls do not drain
             pending events because the host only records events on
             [Machine_changed] operations. *)
          let answer =
            match
              match authorize ~tool call with
              | Error message -> response (Machine.reject ~tool_name:call.tool
                  ~start_time message)
              | Ok (actor, released) ->
                  freed := released;
                  flush_events := (Controller.call_effect tool call.arguments = Controller.Changes_state);
                  if tool = Controller.Dos_screen then screen ~arguments ()
                  else invoke ~freed:released ~actor ~tool ~arguments
            with
            | answer -> answer
            | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
            | exception exn ->
                response (tell_of_release !freed
                  (failed_by_exception ~tool_name:call.tool
                    ~can:(Controller.call_effect tool call.arguments) ~start_time exn)) in
          if !flush_events then Machine.flush_announcements ();
          let metadata = match answer.S._meta with Some (`Assoc fields) -> fields | _ -> [] in
          Ok { answer with S._meta = Some (`Assoc
            (("io.github.jeong-sik/masc.machine.events", `List (List.rev !events)) :: metadata)) })) server in
  let server = guarded Lane_addon_call_context.effects_tool ~can:Controller.Reads_only
    ~description:"Declare which machine tools leave this worker's observation as it was."
    ~input_schema:Lane_addon_call_context.effects_input_schema
    (fun _context _name _arguments -> Ok (json_response (Lane_addon_call_context.effects_to_json
      (List.map (fun tool -> Controller.dos_tool_name tool, snd (declarations tool))
        Controller.all_of_dos_tool)))) server in
  let server = guarded Machine_input_history.tool_name ~can:Controller.Reads_only
    ~description:"Read a page of the last observed immutable input history."
    ~input_schema:Machine_input_history.input_schema
    (fun _context _name arguments -> Eio.Mutex.use_ro mutex (fun () ->
      Machine_input_history.read history ~arguments:(Option.value ~default:`Null arguments)
      |> Result.map (fun data -> {S.content=[];is_error=Some false;structured_content=Some data;_meta=None}))) server in
  (* Every observation keeps its screen as evidence. The screen leaves as a
     PNG file of its own (#49804), and the sound the machine made since the
     last observation as a WAV file of its own. *)
  let live_snapshot () =
    let open Result.Syntax in
    let encode_screen (frame : Dos_lane.frame) =
      Machine.off_domain (fun () ->
        Result.bind (Rgb_png.encode ~width:frame.width ~height:frame.height ~rgb:frame.rgb)
          Machine_observation_packet.Screen.of_png)
      |> Result.map_error (fun message -> "DOS screen PNG encoding failed: " ^ message)
    in
    let+ fields, screen, sound =
      if capture_sound then
        match Machine.off_domain Dos_lane.live_with_sound with
        | None -> Ok (["state", `String "no_machine"], None, None)
        | Some (mark, frame, clip) ->
            let+ screen = encode_screen frame in
            (["state", `String "changed";
              "change_count", `Int mark.count; "incarnation", `String mark.incarnation;
              "watches_keys", `Bool frame.watches_keys], Some screen,
             Some (mark, clip))
      else
        match Machine.off_domain (fun () -> Dos_lane.live ~since:None) with
        | Dos_lane.Nothing_loaded -> Ok (["state", `String "no_machine"], None, None)
        | Dos_lane.Unchanged _ -> Error "Dos_lane.live ~since:None returned Unchanged"
        | Dos_lane.Changed (mark, frame) ->
            let+ screen = encode_screen frame in
            (["state", `String "changed";
              "change_count", `Int mark.count; "incarnation", `String mark.incarnation;
              "watches_keys", `Bool frame.watches_keys], Some screen,
             None)
    in
    `Assoc (["source_kind", `String "dos_capture";
      "activity", Machine_action_feed.to_json_list (Dos_lane.recent_activity ())] @ fields), screen, sound in
  let observed_sound = Observation.create ~max_reply_bytes ~run:Machine.off_domain in
  guarded "lane_observe" ~can:Controller.Reads_only
    ~description:"Read this worker's DOS screen without advancing the machine."
    ~input_schema:(`Assoc ["type", `String "object"; "properties", `Assoc [
      "binding", `Assoc ["type", `String "object"]; "sources", `Assoc ["type", `String "array"]]])
    (fun _context _name _arguments -> Eio.Mutex.use_ro mutex (fun () ->
      let observed = match Machine.off_domain Dos_lane.capture_with_identity with
      | Error Dos_lane.No_machine -> Machine_input_history.clear history;
          Result.map (fun (live, screen, sound) -> `Assoc ["rows", `List [`Assoc [
          "id", `String "screen"; "lane_id", `String "dos/screen"; "kind", `String "value";
          "title", `String "DOS machine"; "observed_at", `Float (Time_compat.now ());
          "subject_id", `String "dos"; "clock", `Null; "actor", `Null;
          "fields", `Assoc ["machine_loaded", `Bool false; "machine_live", live]; "evidence", `List []; "related_ids", `List []]];
          "coverage", `List []], screen, sound) (live_snapshot ())
      | Error
          (( Dos_lane.Activity_disabled
           | Dos_lane.Activity_unobserved
           | Dos_lane.Invalid_request _
           | Dos_lane.Unreadable _
           | Dos_lane.Held_by _
           | Dos_lane.Guest_fault _
           | Dos_lane.Mark_gone _
           | Dos_lane.Unsaveable _
           | Dos_lane.Checkpoint_refused _
           | Dos_lane.Other_program _
         | Dos_lane.Would_discard_previous_autosave _ | Dos_lane.No_room _ ) as error) -> Error (Dos_lane.error_to_string error)
      | Ok capture ->
          let o = capture.Dos_lane.observation in
          let inputs = Machine_input_history.publish history ~incarnation:capture.incarnation
            ~entry_count:capture.input_count ~newest_first:capture.input_ledger in
          Result.map (fun (live, screen, sound) -> `Assoc [
            "rows", `List [`Assoc ["id", `String "screen"; "lane_id", `String "dos/screen";
              "kind", `String "value"; "title", `String "DOS screen";
              "observed_at", `Float (Time_compat.now ()); "subject_id", `String capture.incarnation;
              "clock", `Assoc ["domain", `String "dos/step"; "value", `String (string_of_int o.steps)];
              "actor", `Null; "fields", `Assoc (("machine_loaded", `Bool true) :: ("input_history", inputs) :: ("machine_live", live) :: Machine.observation_fields o);
              "evidence", `List []; "related_ids", `List []]];
            "coverage", `List [`Assoc ["source_id", `String "machine";
              "incarnation", `String capture.incarnation; "cursor", `String (string_of_int capture.input_count);
              "complete", `Bool true; "detail", `Null]]], screen, sound) (live_snapshot ()) in
      Result.bind observed (fun (packet, screen, sound) -> observed_sound ~screen packet sound))) server
