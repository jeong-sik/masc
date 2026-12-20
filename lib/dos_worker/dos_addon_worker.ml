module S = Mcp_protocol.Mcp_types
module Server = Mcp_protocol_eio.Server
module Controller = Machine_controller_contract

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
let frame_after_input = function
  | Controller.Dos_step | Controller.Dos_press | Controller.Dos_click | Controller.Dos_type -> true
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

let json_response data : S.tool_result =
  { content = [S.TextContent {type_="text";text=Yojson.Safe.to_string data;annotations=None}];
    is_error=Some false;structured_content=Some data;_meta=None }

(* The one place an exception that escaped a handler stops. The MCP server
   loop does not catch handler exceptions, and the worker is the process that
   holds the machine, so an exception left to run its course ends the worker
   and the machine with it. The container's log driver is [none], so the
   exception and its backtrace ride in the result: they are the only record.

   The outcome is [Effect_outcome_unknown]: the exception says nothing about
   whether the call moved the machine. Cancellation is not a failure of the
   call and goes on unwinding. *)
let failed_by_exception ~tool_name ~start_time exn : S.tool_result =
  let backtrace = Printexc.get_backtrace () in
  let described = Printexc.to_string exn in
  let data =
    `Assoc
      (("exception", `String described)
       :: (if backtrace = "" then [] else [ ("backtrace", `String backtrace) ]))
  in
  response
    (Tool_result.make_err ~tool_name ~class_:Tool_result.Runtime_failure ~start_time
       ~effect_disposition:Tool_result.Effect_outcome_unknown ~data
       (Printf.sprintf
          "%s raised %s inside the DOS worker. The worker is still running and the \
           machine may have moved: read masc_dos_screen before sending more input."
          tool_name described))
;;

let contained ~tool_name f =
  let start_time = Tool_timing.start () in
  match f () with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn -> Ok (failed_by_exception ~tool_name ~start_time exn)
;;

let guarded name ?description ?input_schema handler server =
  Server.tool name ?description ?input_schema
    (fun context tool_name arguments ->
      contained ~tool_name:name (fun () -> handler context tool_name arguments))
    server

let schemas () = List.map (fun tool ->
  match Tool_definition_embedded.find (Controller.dos_tool_name tool) with
  | Ok definition -> tool, definition.Tool_definition_toml.schema
  | Error message -> invalid_arg message) Controller.all_of_dos_tool

(* One classification gives both answers: MCP [readOnlyHint] for any client,
   and the observation effect the host reads on the private effect port before
   it skips the observation that otherwise follows a call. A seat that polls
   the screen then does not copy a frame each time. *)
let declarations tool = match Controller.call_effect tool with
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
    (Some (if capture_sound then Dos_worker_sound.most_samples ~max_reply_bytes else 0));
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
         | Dos_lane.Unsaveable _
         | Dos_lane.Checkpoint_refused _
         | Dos_lane.Other_program _
         | Dos_lane.Would_discard_previous_autosave _ | Dos_lane.No_room _ ) as error) -> Error (Dos_lane.error_to_string error) in
  let authorize ~tool (call : Lane_addon_call_context.t) =
    let need = Controller.controller_need tool in
    let controlled = match need with
      | Controller.Takes_controller | Controller.Hands_controller -> true
      | Controller.No_controller -> false in
    let open Result.Syntax in
    let* actor = match call.principal with
      | Keeper name | Authenticated_agent name | Host_actor name ->
          Validation.Id_shape.parse name |> Result.map (fun _ -> name)
      | (Operator | Anonymous) as principal ->
          if controlled then
            Error "DOS controller calls require a verified named host principal"
          else if writes_slots tool then
            Error "DOS saves and deletes require a verified named host principal"
          else Ok (Lane_addon_call_context.actor_label principal) in
    let* released_controller = if not controlled then Ok false else
      match call.controller with
      | None -> Error "DOS controller operations require host admission"
      | Some admission ->
          let* current = holder () in
          if current <> admission.observed_holder then Error "DOS controller changed since host admission"
          else
            let* () = match need with
              | Controller.Hands_controller ->
                  let* target = Machine.pass_target call.arguments in
                  if target = admission.handoff_target then Ok ()
                  else Error "DOS handoff target differs from host admission"
              | Controller.Takes_controller | Controller.No_controller -> Ok () in
            (match admission.observed_holder, admission.release with
             | Some departed, Some _ when not (String.equal departed actor) ->
                 (match Machine.off_domain (fun () -> Dos_lane.release_left ~holder:departed
                   ~announce:ignore) with
                  | Ok true -> Ok true
                  | Ok false -> Error "DOS controller changed before release"
                  | Error error -> Error (Dos_lane.error_to_string error))
             | _, None -> Ok false
             | None, Some _ | Some _, Some _ -> Error "invalid DOS controller release admission") in
    Ok (actor, released_controller) in
  (* The input has already moved the machine when this runs, so a frame that
     cannot be captured is said in the answer and does not turn the call into a
     failure: the caller would repeat an input that landed. *)
  let frame_blocks () =
    let missing reason = S.TextContent {type_="text"; annotations=None;
      text="include_frame: the input was applied and the frame is missing (" ^ reason
        ^ "). Read it with masc_dos_screen."} in
    match Machine.capture_png () with
    | Ok {png; _} -> [png_content png]
    | Error (Machine.Lane error) -> [missing (Dos_lane.error_to_string error)]
    | Error (Machine.Encode message) -> [missing message] in
  let invoke ~released_controller ~actor ~tool ~arguments =
    let result = Machine.dispatch ~base_path ~slot_cap ~agent:actor ~tool ~arguments in
    let result = match result with
      | Tool_result.Failed failure when released_controller ->
          Tool_result.Failed {failure with effect_disposition=Tool_result.Proven_post_effect}
      | (Tool_result.Completed _ | Tool_result.Deferred _ | Failed _) as result -> result in
    match result with
    | Tool_result.Completed _ when frame_after_input tool && Tool_args.get_bool arguments "include_frame" false ->
        response ~extra_content:(frame_blocks ()) result
    | Tool_result.Completed _ | Tool_result.Deferred _ | Tool_result.Failed _ -> response result in
  let screen ~arguments () =
    let tool_name = Controller.dos_tool_name Controller.Dos_screen
    and start_time = Tool_timing.start () in
    let failure error result =
      let answer = response result in
      let fields = match answer.S._meta with Some (`Assoc fields) -> fields | None | Some _ -> [] in
      {answer with S._meta = Some (`Assoc (Controller.screen_error_meta_field error :: fields))} in
    let ints = if Tool_args.get_bool arguments "include_ints" false then [Machine.int_trail_field ()] else [] in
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
        | Dos_lane.Unsaveable _
        | Dos_lane.Checkpoint_refused _
        | Dos_lane.Other_program _
        | Dos_lane.Would_discard_previous_autosave _ | Dos_lane.No_room _ ) as error ->
          failure Controller.Screen_capture_failed (Machine.of_lane ~base_path ~tool_name ~start_time (Error error)) in
    let pad observation = if not (Tool_args.get_bool arguments "include_pad" false) then [] else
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
    if not (Tool_args.get_bool arguments "include_frame" true) then
      match Machine.off_domain Dos_lane.screen with
      | Error error -> lane_failure error
      | Ok observation ->
          response (Machine.of_lane ~base_path ~tool_name ~start_time
            ~extra:([Machine.core_field] @ pad observation @ ints) (Ok observation))
    else
    match Machine.capture_png () with
    | Error (Machine.Lane error) -> lane_failure error
    | Error (Machine.Encode message) ->
        failure Controller.Screen_encode_failed (Machine.image_capture_failed ~tool_name ~start_time message)
    | Ok {observation; width; height; png} ->
        response ~extra_content:[png_content png]
          (Machine.of_lane ~base_path ~tool_name ~start_time
            ~extra:(Machine.png_fields ~width ~height ~png @ [Machine.core_field] @ pad observation @ ints) (Ok observation)) in
  let schemas = schemas () in
  let server = Server.create ~name:"masc-dos-addon" ~version:Build_version.current () in
  let server = List.fold_left (fun server (tool, (schema : Masc_domain.tool_schema)) ->
    Server.add_tool (definition tool schema) (fun _context _name _arguments ->
      Ok (response (Tool_result.make_err ~tool_name:schema.name ~start_time:(Tool_timing.start ())
        ~class_:Tool_result.Policy_rejection ~effect_disposition:Tool_result.Proven_pre_effect
        "Machine calls require the host caller-context control port"))) server) server schemas in
  let server = guarded Controller.release_tool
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
             | Dos_lane.Unsaveable _
             | Dos_lane.Checkpoint_refused _
             | Dos_lane.Other_program _
         | Dos_lane.Would_discard_previous_autosave _ | Dos_lane.No_room _ ) as error) -> response (Machine.reject ~tool_name:Controller.release_tool
            ~start_time:(Tool_timing.start ()) (Dos_lane.error_to_string error)) in
      Ok {answer with S._meta=Some (`Assoc ["io.github.jeong-sik/masc.machine.events",
        `List (List.rev !events)])})) server in
  let server = guarded Controller.snapshot_tool
    ~description:"Read the current controller for host credential admission."
    ~input_schema:(`Assoc ["type", `String "object"; "additionalProperties", `Bool false])
    (fun _context _name _arguments -> Eio.Mutex.use_ro mutex (fun () ->
      Result.map (fun holder -> json_response (`Assoc ["holder",
        (match holder with None -> `Null | Some name -> `String name)])) (holder ()))) server in
  let server = guarded Lane_addon_call_context.tool_name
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
      match Tool_input_contract.check_arguments ~contract:Tool_input_contract.Host_tool ~schema:(Some schema.input_schema)
        ~name:schema.name ~args:call.arguments with
      | Error error -> Ok (response (Tool_input_contract.rejection_result ~start_time:validation error))
      | Ok (arguments, _) ->
          events := [];
          let start_time = Tool_timing.start () in
          let flush_events = ref false in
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
              | Ok (actor, released_controller) ->
                  flush_events := (Controller.call_effect tool = Controller.Changes_state);
                  if tool = Controller.Dos_screen then screen ~arguments ()
                  else invoke ~released_controller ~actor ~tool ~arguments
            with
            | answer -> answer
            | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
            | exception exn -> failed_by_exception ~tool_name:call.tool ~start_time exn in
          if !flush_events then Machine.flush_announcements ();
          let metadata = match answer.S._meta with Some (`Assoc fields) -> fields | _ -> [] in
          Ok { answer with S._meta = Some (`Assoc
            (("io.github.jeong-sik/masc.machine.events", `List (List.rev !events)) :: metadata)) })) server in
  let server = guarded Lane_addon_call_context.effects_tool
    ~description:"Declare which machine tools leave this worker's observation as it was."
    ~input_schema:Lane_addon_call_context.effects_input_schema
    (fun _context _name _arguments -> Ok (json_response (Lane_addon_call_context.effects_to_json
      (List.map (fun tool -> Controller.dos_tool_name tool, snd (declarations tool))
        Controller.all_of_dos_tool)))) server in
  let server = guarded Machine_input_history.tool_name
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
              "change_count", `Int mark.count; "incarnation", `String mark.incarnation], Some screen,
             Some (mark, clip))
      else
        match Machine.off_domain (fun () -> Dos_lane.live ~since:None) with
        | Dos_lane.Nothing_loaded -> Ok (["state", `String "no_machine"], None, None)
        | Dos_lane.Unchanged _ -> Error "Dos_lane.live ~since:None returned Unchanged"
        | Dos_lane.Changed (mark, frame) ->
            let+ screen = encode_screen frame in
            (["state", `String "changed";
              "change_count", `Int mark.count; "incarnation", `String mark.incarnation], Some screen,
             None)
    in
    `Assoc (["source_kind", `String "dos_capture";
      "activity", Machine_action_feed.to_json_list (Dos_lane.recent_activity ())] @ fields), screen, sound in
  (* The clip the last reply carried for its mark. Dos_lane seals one clip a
     mark; this keeps the part of it that fitted, so a second observation of
     the mark answers with the same WAV unless the rest of the reply grew. *)
  let last_sound = ref None in
  let observed_sound ~screen packet = function
    | None -> Result.map json_response
        (Machine_observation_packet.encode ~screen ~sound:Machine_observation_packet.Sound.off packet)
    | Some ((mark : Dos_lane.change_mark), clip) ->
        let clip = match !last_sound with
          | Some ((seen : Dos_lane.change_mark), kept)
            when seen.count = mark.count && String.equal seen.incarnation mark.incarnation -> kept
          | Some _ | None -> clip in
        let reply sound = Result.map json_response (Machine_observation_packet.encode ~screen ~sound packet) in
        Result.map (fun (kept, answer) -> last_sound := Some (mark, kept); answer)
          (Machine.off_domain (fun () -> Dos_worker_sound.fit ~max_reply_bytes ~reply clip)) in
  guarded "lane_observe" ~description:"Read this worker's DOS screen without advancing the machine."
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
