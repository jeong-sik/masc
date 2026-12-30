open Test_keeper_vision_tool_fixture

module Vt = Masc.Keeper_vision_tool


let test_browser_screenshot_reaches_vision_reader () =
  with_temp_base (fun ambient_base ->
    let base_path = Filename.concat ambient_base "served-workspace" in
    Unix.mkdir base_path 0o700;
    let config = Masc.Workspace.default_config base_path in
    with_temp_runtime_toml single_vision_runtime_toml (fun () ->
      let meta = make_meta "browser-screenshot" in
      let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
      let image_bytes = Base64.decode_exn encoded in
      let viewport = `Assoc ["documentId", `String "captured-document";
        "width", `Float 800.; "height", `Float 600.;
        "scrollX", `Float 0.; "scrollY", `Float 120.] in
      let verify_pointer_receipt source data =
        let field key = Yojson.Safe.Util.member key data in
        assert (assoc_string "source" data = source);
        assert (field "viewport" = viewport);
        let route = match field "clientId" with `String _ as id -> ["clientId", id] | _ -> [] in
        let request = Masc.Browser_interaction.parse (`Assoc (route @ [
          "lane", field "source"; "tabId", field "tabId";
          "expectedUrl", field "url"; "viewport", field "viewport";
          "action", `String "click_at";
          "point", `Assoc ["x", `Float 0.5; "y", `Float 0.25]])) in
        match request with
        | Ok {action = Browser_lane.Click_at {viewport = observed; _}; _} ->
          assert (observed.document_id = "captured-document");
          assert (observed.scroll_y = 120.)
        | _ -> failwith "persisted screenshot cannot address its observed viewport" in
      let seen_image = ref false in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages ?tools:_ () =
        seen_image := List.exists (fun (message : Llm_provider.Types.message) ->
          List.exists (function
            | Llm_provider.Types.Image {media_type="image/png";source=Llm_provider.Types.Base64 data} -> data=encoded
            | _ -> false) message.content) messages;
        Ok (ok_response "stored browser pixels reached vision") in
      Eio_main.run (fun env ->
        Time_compat.set_clock (Eio.Stdenv.clock env);
        Eio.Switch.run (fun sw ->
          let client suffix browser =
            let raw="30000000-0000-4000-8000-" ^ suffix in
            {Browser_lane.client_id=Result.get_ok (Browser_lane.client_id_of_string raw);
              browser;version="fixture";transport=Browser_lane.Ego_task_space;engine_version="155.0.1";
              space=Some {Browser_lane.id=int_of_string suffix;name="fixture Space"}} in
          let first=client "000000000001" Browser_lane.Ego_lite in
          let second=client "000000000002" Browser_lane.Ego_lite in
          let live_calls=ref [] in
          let respond ~route verb =
            (match route with
             | Browser_lane.Live_route (Some id) -> live_calls:=id::!live_calls;
                 assert (id=first.client_id)
             | Live_route None -> failwith "unexpected screenshot route");
            let data=match verb with
              | Browser_lane.Page_capture {tab_id=73;options=None} -> `Assoc ["tabId",`Int 73;
                  "url",`String "https://example.org/form";"title",`String "Form";
                  "mimeType",`String "image/png";"viewport",viewport;"data",`String encoded]
              | Page_elements {tab_id=Some 73;_} -> `Assoc ["tabId",`Int 73;"elements",`List []]
              | _ -> failwith "unexpected screenshot command" in
            Browser_lane.Answered (`Assoc ["ok",`Bool true;"data",data]) in
          Browser_addon_fixture.with_workers ~env ~config
            ~workers:[{serves=Browser_lane.Backend.Ego;clients=[first;second];exports=true}]
            ~respond:(fun ~serves:_ ~route verb -> respond ~route verb) (fun _workers ->
          reinit_vision_runtime_from_stack ();
          let client_id = Browser_lane.client_id_to_string first.client_id in
          let screenshot = `Assoc ["lane",`String "live";"clientId",`String client_id;
            "mode",`String "screenshot";"tabId",`Int 73] in
          let result = Masc.Keeper_tool_in_process_runtime.handle_browser_read_with_outcome
            ~config ~meta ~args:screenshot in
          assert (result.disposition = Tool_result.Completed ());
          let data = match result.data with Some data -> data | None -> failwith "no screenshot metadata" in
          assert (not (String_util.contains_substring result.raw_output encoded));
          (* The call names the one attachment it stored, from the store's
             record of the write. *)
          assert (List.map Agent_core_sha256.to_hex result.made_attachments
                  = [ assoc_string "artifact" data ]);
          verify_pointer_receipt "live" data;
          (* A caller with no Keeper workspace gets the observation as text and
             the checked PNG as an image block, and the observation without
             the bytes. *)
          (match Masc.Browser_addon_tools.handle ~config ~access:Masc.Lane_addon_sources.Operator_configuration
              ~principal:Lane_addon_call_context.Operator ~reserved:[] ~keeper_name:None
              ~tool:Masc.Browser_capabilities.Read ~tool_name:"masc_browser_read" ~start_time:(Tool_timing.start ())
              screenshot with
           | Tool_result.Completed {content_blocks=Some [Llm_provider.Types.Text text;
               Llm_provider.Types.Image {media_type="image/png";source=Base64 image}];data=observed;_}, [] ->
               assert (image=encoded);
               assert (Yojson.Safe.from_string text=observed);
               assert (Yojson.Safe.Util.member "data" observed=`Null);
               assert (Yojson.Safe.Util.member "viewport" observed=viewport);
               assert (Yojson.Safe.Util.(observed |> member "browserSelection" |> member "lane")=`String "live");
               assert (assoc_string "url" observed="https://example.org/form")
           | (Tool_result.Completed _|Deferred _|Failed _), _ -> failwith "a screenshot without a Keeper did not return its image block, or stored one");
          let handle = assoc_string "artifact" data in
          let root_dir = Vt.vision_store_dir ~base_path ~keeper_name:meta.name () in
          (* The test executable adopts the last workspace it opened, which
             after the attach is the served one, so the ambient store is
             named by its base, not read from the adopted workspace. *)
          let ambient_dir = Vt.vision_store_dir ~base_path:ambient_base ~keeper_name:meta.name () in
          assert (root_dir <> ambient_dir);
          let att_store = Attachment_store.create ~base_path in
          let ambient_att_store = Attachment_store.create ~base_path:ambient_base in
          let sha256 = Result.get_ok (Agent_core_sha256.of_hex handle) in
          (match Attachment_store.get_meta_by_sha256 att_store ~sha256 with
           | Ok (Some m) ->
             assert (String.equal (Attachment_store.retention_to_wire_string m.retention) "ephemeral")
           | _ -> failwith "browser screenshot must be stored as ephemeral in workspace Attachment_store");
          assert (Attachment_store.get_meta_by_sha256 ambient_att_store ~sha256 = Ok None);
          let wrong_config = Masc.Workspace.default_config ambient_base in
          let wrong = Masc.Keeper_image_read.handle ~config:wrong_config ~meta
            ~args:(`Assoc ["artifact",`String handle]) () in
          assert (wrong.disposition <> Tool_result.Completed ());
          (* A native image read failure keeps its code in the typed data;
             the raw output is the store's sentence. *)
          let wrong_data = match wrong.data with
            | Some data -> data
            | None -> failwith "native read failure did not retain its typed data" in
          assert (assoc_string "error" wrong_data = "artifact_not_found");
          let wrong_reader = Vt.handle ~base_path:ambient_base ~complete ~sw
            ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~meta ~args:(artifact_args handle) () |> json_of_output in
          assert (assoc_string "error" wrong_reader = "artifact_not_found");
          assert (not !seen_image);
          let reader = Vt.handle ~base_path ~complete ~sw ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~meta ~args:(artifact_args handle) () |> json_of_output in
          assert (!seen_image);
          assert (assoc_string "text" reader = "stored browser pixels reached vision");
          (match Attachment_store.get_meta_by_sha256 att_store ~sha256 with
           | Ok (Some m) ->
             assert (String.equal (Attachment_store.retention_to_wire_string m.retention) "durable")
           | _ -> failwith "vision reader must promote browser screenshot to durable");
          assert (Attachment_store.get_meta_by_sha256 ambient_att_store ~sha256 = Ok None);
          let native = Masc.Keeper_image_read.handle ~config ~meta
            ~args:(`Assoc ["artifact",`String handle]) () in
          assert (native.disposition = Tool_result.Completed ());
          (match native.content_blocks with
           | Some [Llm_provider.Types.Text _; Llm_provider.Types.Image {source=Base64 data;_}] ->
               assert (Base64.decode_exn data = image_bytes)
           | _ -> failwith "workspace-bound screenshot did not reach native image reader");
          let module Context = Masc.Keeper_context_core in
          let checkpoint_keeper = "browser-checkpoint" in
          let checkpoint_base = Filename.concat base_path "sessions" in
          let checkpoint_trace = "browser-image-scope" in
          let session = Context.create_session ~session_id:checkpoint_trace ~base_dir:checkpoint_base in
          let context = Context.create ~eio:true ~system_prompt:"scoped image checkpoint"
            |> fun ctx -> Context.append ctx (Agent_core.Types.make_message ~role:User
                 [Agent_core.Types.Image {media_type="image/png";source=
                   (match (Tool_blob_media_store.of_base_path ~base_path).put
                            ~media_type:"image/png" ~raw:image_bytes with
                    | Ok stored -> Agent_core.Types.Stored stored
                    | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error)))}]) in
          (match Context.save_agent_core_checkpoint
             ~keeper_name:checkpoint_keeper ~session ~agent_name:checkpoint_keeper ~ctx:context with
           | Ok _ -> ()
           | Error error -> failwith (Context.checkpoint_write_error_to_string
               ~persistence_error_to_string:Fun.id error));
          let checkpoint = match Context.load_context_from_checkpoint ~trace_id:checkpoint_trace ~base_dir:checkpoint_base with
            | _,Some ctx -> ctx | _,None -> failwith "scoped image checkpoint disappeared" in
          (match Context.messages_of_context checkpoint with
           | [{content=[Agent_core.Types.Image _];_}] -> ()
           | _ -> failwith "checkpoint must preserve canonical Image block without destructive eviction");
          assert (Vt.load_artifact ~dir:root_dir (Result.get_ok (Agent_core_sha256.of_hex handle)) = Ok image_bytes);
          (* Each read below goes to the named client once. *)
          live_calls := [];
          List.iter (fun mode ->
            let result=Masc.Keeper_tool_in_process_runtime.handle_browser_read_with_outcome ~config ~meta
              ~args:(`Assoc ["lane",`String "live";"clientId",`String client_id;
                "mode",`String mode;"tabId",`Int 73]) in
            assert (List.length !live_calls=(if mode="elements" then 1 else 2));
            assert (not (List.mem second.client_id !live_calls));
            assert (result.disposition = Tool_result.Completed ());
            let data = match result.data with Some data -> data | None -> failwith "missing client receipt" in
            assert (assoc_string "clientId" data = client_id);
            (* The stored screenshot is rebuilt from checked fields; the
               connection's transport is one of them. *)
            assert (assoc_string "transport" data = "ego_task_space");
            if mode = "screenshot" then verify_pointer_receipt "live" data) ["elements";"screenshot"])))))

let test_native_browser_screenshot_artifact_scope () =
  with_temp_base (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "native-browser-screenshot" in
    let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let space : Browser_lane.ego_space = {id=51;name="SDK Space"} in
    let client_id = Result.get_ok (Browser_lane.client_id_of_string "30000000-0000-4000-8000-000000000051") in
    let client : Browser_lane.client_info = {client_id;browser=Ego_lite;version="fixture";
      transport=Ego_task_space;engine_version="155.0.1";space=Some space} in
    let expected = ref (Result.get_ok (Browser_lane.Capture.of_json (`Assoc []))) in
    let echo = ref None and extra = ref [] in
    let respond ~route verb =
      assert (route=Browser_lane.Live_route (Some client_id));
      match verb with
      | Browser_lane.Page_capture {tab_id=73;options=Some options} ->
        assert (options = !expected);
        let echoed = match !echo with None -> Browser_lane.Capture.to_json options | Some value -> value in
        Browser_lane.Answered (`Assoc ["ok",`Bool true;"data",`Assoc ([
          "tabId",`Int 73;"url",`String "https://example.org/form";"title",`String "Form";
          "mimeType",`String "image/png";"captureOptions",echoed;
          "data",`String encoded] @ !extra)])
      | _ -> failwith "native screenshot request lost its options or target" in
    Eio_main.run (fun env ->
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Browser_addon_fixture.with_workers ~env ~config
        ~workers:[{serves=Browser_lane.Backend.Ego;clients=[client];exports=true}]
        ~respond:(fun ~serves:_ ~route verb -> respond ~route verb) (fun _workers ->
        reinit_vision_runtime_from_stack ();
        let capture options = Masc.Keeper_tool_in_process_runtime.handle_browser_read_with_outcome
          ~config ~meta ~args:(`Assoc ["lane",`String "live";
            "clientId",`String (Browser_lane.client_id_to_string client_id);
            "tabId",`Int 73;"mode",`String "screenshot";"screenshotOptions",options]) in
        List.iter (fun options ->
          expected := Result.get_ok (Browser_lane.Capture.of_json options);
          let result = capture options in
          assert (result.disposition = Tool_result.Completed ());
          let data = match result.data with Some data -> data | None -> failwith "no native image metadata" in
          assert (assoc_string "scope" data = "page");
          assert (Yojson.Safe.Util.member "captureOptions" data = Browser_lane.Capture.to_json !expected);
          (match data with `Assoc fields -> assert (not (List.mem_assoc "viewport" fields))
           | _ -> failwith "native image metadata must be an object");
          assert (Yojson.Safe.Util.member "browserSpace" data = Browser_lane.ego_space_to_json space);
          assert (assoc_string "clientId" data = Browser_lane.client_id_to_string client_id);
          assert (assoc_string "transport" data = "ego_task_space");
          assert (Yojson.Safe.Util.member "width" data = `Int 1);
          assert (Yojson.Safe.Util.member "height" data = `Int 1);
          assert (not (String_util.contains_substring result.raw_output encoded));
          let handle = assoc_string "artifact" data in
          let root_dir = Vt.vision_store_dir ~base_path ~keeper_name:meta.name () in
          assert (Vt.load_artifact ~dir:root_dir (Result.get_ok (Agent_core_sha256.of_hex handle)) = Ok (Base64.decode_exn encoded));
          let native = Masc.Keeper_image_read.handle ~config ~meta
            ~args:(`Assoc ["artifact",`String handle]) () in
          assert (native.disposition = Tool_result.Completed ());
          (match native.content_blocks with
           | Some [Llm_provider.Types.Text _;Llm_provider.Types.Image {source=Base64 data;media_type="image/png"}] ->
             assert (data=encoded)
           | _ -> failwith "native capture artifact did not reach the image reader"))
          [`Assoc [];`Assoc ["fullPage",`Bool true;"scale",`String "css";"raw",`Bool true]];
        let options = Browser_lane.Capture.to_json !expected in
        let list_meta_files () =
          let meta_root = List.fold_left Filename.concat base_path [ ".masc"; "attachments"; "meta" ] in
          if not (Sys.file_exists meta_root) then []
          else
            Sys.readdir meta_root |> Array.to_list |> List.concat_map (fun shard ->
              let d = Filename.concat meta_root shard in
              Sys.readdir d |> Array.to_list |> List.map (fun f -> shard ^ "/" ^ f))
            |> List.sort String.compare
        in
        let stored = list_meta_files () in
        echo := Some (`Assoc []);
        assert ((capture options).disposition <> Tool_result.Completed ());
        echo := None;
        extra := ["viewport",`Assoc ["documentId",`String "forged-pointer-frame";
          "width",`Float 800.;"height",`Float 600.;"scrollX",`Float 0.;"scrollY",`Float 0.]];
        assert ((capture options).disposition <> Tool_result.Completed ());
        assert (list_meta_files () = stored))))

(* What a workflow's screenshot steps took, from the browser worker to the model
   that asked for them and to the files it can open again. *)
let test_workflow_pictures_reach_the_model () =
  with_temp_base (fun base_path ->
    let module Pictures = Masc.Browser_workflow_pictures in
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "workflow-pictures" in
    let png ~width ~height =
      Result.get_ok (Rgb_png.encode ~width ~height ~rgb:(String.make (3 * width * height) 'x')) in
    let first = png ~width:3 ~height:2 and second = png ~width:5 ~height:4 in
    let client_id = Result.get_ok (Browser_lane.client_id_of_string "30000000-0000-4000-8000-000000000052") in
    let client : Browser_lane.client_info = {client_id;browser=Ego_lite;version="fixture";
      transport=Ego_task_space;engine_version="155.0.1";space=Some {id=52;name="fixture Space"}} in
    let place : Pictures.place = {url="https://example.org/form";title="Form";
      viewport={document_id="d1";width=800.;height=600.;scroll_x=0.;scroll_y=120.};
      region={x=40.;y=80.;width=3.;height=2.};clicks=[0]} in
    let taken = [Pictures.taken ~index:1 (Ok place) (Ok first);
      Pictures.taken ~index:2 (Ok place) (Error "ego wrote no screenshot file");
      Pictures.taken ~index:4 (Error "the page moved while the picture was taken") (Ok second)] in
    let outcome = ref [] in
    let respond ~route:_ = function
      | Browser_lane.Page_native_workflow _ ->
        Browser_lane.Answered (`Assoc (!outcome @ ["data",
          `Assoc (("tabId",`Int 73)::("action",`String "workflow")::Pictures.fields taken)]))
      | _ -> failwith "unexpected browser command" in
    let request = `Assoc ["clientId",`String (Browser_lane.client_id_to_string client_id);
      "tabId",`Int 73;"expectedUrl",`String "https://example.org/form";"action",`String "workflow";
      "steps",`List (List.map (fun method_ -> `Assoc ["method",`String method_])
        ["title";"screenshot";"screenshot";"url";"screenshot"])] in
    let pictures receipt = Yojson.Safe.Util.(receipt |> member "pictures" |> to_list) in
    (* Every entry keeps its place. The two that hold a picture name its file. *)
    let kept receipt = match pictures receipt with
      | [one;absent;two] ->
        assert (List.map (Yojson.Safe.Util.member "index") [one;absent;two] = [`Int 1;`Int 2;`Int 4]);
        assert (Yojson.Safe.Util.member "artifact" absent = `Null);
        assert (Yojson.Safe.Util.member "unavailable" absent = `String "ego wrote no screenshot file");
        [one;two]
      | _ -> failwith "a screenshot step lost its entry" in
    let hides_pixels text = List.for_all (fun bytes ->
      not (String_util.contains_substring text (Base64.encode_string bytes))) [first;second] in
    Eio_main.run (fun env ->
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Browser_addon_fixture.with_workers ~env ~config
        ~workers:[{serves=Browser_lane.Backend.Ego;clients=[client];exports=true}]
        ~respond:(fun ~serves:_ ~route verb -> respond ~route verb) (fun _workers ->
        reinit_vision_runtime_from_stack ();
        let run () = Masc.Keeper_tool_in_process_runtime.handle_browser_interact_with_outcome ~config ~meta ~args:request in
        let opens_again entry bytes =
          let read = Masc.Keeper_image_read.handle ~config ~meta
            ~args:(`Assoc ["artifact",Yojson.Safe.Util.member "artifact" entry]) () in
          match read.content_blocks with
          | Some [Llm_provider.Types.Text _;Llm_provider.Types.Image {source=Base64 data;_}] ->
            assert (Base64.decode_exn data = bytes)
          | _ -> failwith "a workflow's picture cannot be opened again" in
        outcome := ["ok",`Bool true];
        let done_ = run () in
        assert (done_.disposition = Tool_result.Completed ());
        assert (hides_pixels done_.raw_output);
        let entries = kept (Option.get done_.data) in
        (* A reply to Slack posts the files a call made. The Keeper only looked at these. *)
        assert (done_.made_attachments = []);
        assert (List.map (fun entry -> Yojson.Safe.Util.(member "width" entry,member "height" entry)) entries
                = [(`Int 3,`Int 2);(`Int 5,`Int 4)]);
        List.iter2 opens_again entries [first;second];
        (* The model reads the receipt, then each picture under the line that
           names the file its entry names. *)
        (match done_.content_blocks with
         | Some [Text receipt;Text one;Image {source=Base64 image_one;_};Text two;Image {source=Base64 image_two;_}] ->
           assert (Some (Yojson.Safe.from_string receipt) = done_.data);
           assert (List.map Base64.decode_exn [image_one;image_two] = [first;second]);
           List.iter2 (fun line entry ->
             assert (String_util.contains_substring line (assoc_string "attachment_id" entry))) [one;two] entries
         | _ -> failwith "the model was not shown the workflow's pictures in step order");
        (* A caller with no Keeper sees them too, and is told that none was kept. *)
        (match Masc.Browser_addon_tools.handle ~config ~access:Masc.Lane_addon_sources.Operator_configuration
            ~principal:Lane_addon_call_context.Operator ~reserved:[] ~keeper_name:None
            ~tool:Masc.Browser_capabilities.Interact ~tool_name:"masc_browser_interact" ~start_time:(Tool_timing.start ())
            request with
         | Tool_result.Completed {content_blocks=Some [Text _;Text _;Image _;Text _;Image _];data;_},[] ->
           assert (List.for_all (fun entry -> Yojson.Safe.Util.member "notStored" entry <> `Null) (kept data))
         | (Tool_result.Completed _|Deferred _|Failed _),_ -> failwith "a caller without a Keeper lost the pictures");
        (* A failure shows the model no media, so its receipt names the files. *)
        outcome := ["ok",`Bool false;"error",`String "the last step failed"];
        let stopped = run () in
        assert (stopped.disposition = Tool_result.Failed Tool_result.Workflow_rejection);
        let data = Option.get stopped.data in
        assert (hides_pixels (Yojson.Safe.to_string data));
        let entries = kept Yojson.Safe.Util.(data |> member "answer" |> member "payload" |> member "data") in
        assert (stopped.made_attachments = []);
        List.iter2 opens_again entries [first;second])))

let test_browser_screenshot_preserves_space () =
  with_temp_base (fun base_path ->
    let space : Browser_lane.ego_space = {id=51;name="SDK Space"} in
    let encoded="iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let client_id="30000000-0000-4000-8000-000000000001" in
    let result=Masc.Browser_screenshot.persist ~base_path ~keeper_name:"space-screenshot"
      (`Assoc ["tabId",`Int 73;"url",`String "https://example.org";"title",`String "Page";
        "data",`String encoded;"clientId",`String client_id;"browser",`String "masc_browser";"transport",`String "ego_task_space";
        "browserSpace",Browser_lane.ego_space_to_json space]) in
    match result with
    | Error detail -> failwith detail
    | Ok (json, _) ->
      assert (Yojson.Safe.Util.member "browserSpace" json=Browser_lane.ego_space_to_json space);
      assert (assoc_string "clientId" json=client_id);
      assert (assoc_string "browser" json="masc_browser");
      assert (assoc_string "transport" json="ego_task_space");
      assert (Yojson.Safe.Util.member "artifact" json<>`Null))

let test_browser_screenshot_rejects_bad_pixels () =
  with_temp_base (fun _ ->
    List.iter (fun encoded ->
      let result = Masc.Browser_screenshot.persist ~base_path:(Config_dir_resolver.base_path_or_cwd ()) ~keeper_name:"bad-browser-pixels"
        (`Assoc ["tabId",`Int 73;"url",`String "https://example.org";
          "title",`String "Page";"data",`String encoded]) in
      assert (Result.is_error result)) ["not base64!";Base64.encode_string "not a PNG"])

let test_browser_screenshot_rejects_invalid_client () =
  let live_id = `String "30000000-0000-4000-8000-000000000001" in
  List.iter (fun (connection, expected) ->
    let result = Masc.Browser_screenshot.persist ~base_path:(Config_dir_resolver.base_path_or_cwd ()) ~keeper_name:"invalid-browser-client"
      (`Assoc (["tabId",`Int 73;"url",`String "https://example.org";
        "title",`String "Page";"data",`String ""] @ connection)) in
    match result with
    | Error detail when String.equal detail expected -> ()
    | _ -> failwith "malformed routing identity must fail before pixel persistence")
    [["clientId",`String "not-a-client"], "invalid_client_id";
     ["clientId",`Int 73], "invalid_connection_fields";
     ["clientId",live_id], "client_without_transport";
     ["clientId",live_id;"transport",`String "carrier_pigeon"], "unsupported_browser_transport";
     ["transport",`String "ego_task_space"], "invalid_connection_fields";
     ["clientId",live_id;"transport",`String "ego_task_space"], "ego_connection_without_space"]

let test_browser_screenshot_rejects_invalid_observation () =
  with_temp_base (fun _ ->
    let pixels = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    List.iter (fun metadata ->
      let result = Masc.Browser_screenshot.persist ~base_path:(Config_dir_resolver.base_path_or_cwd ()) ~keeper_name:"invalid-observation"
        (`Assoc (metadata @ ["tabId", `Int 73; "url", `String "https://example.org";
          "title", `String "Page"; "data", `String pixels])) in
      assert (Result.is_error result))
      [["source", `String "unknown"];
       ["viewport", `Null];
       ["viewport", `Assoc ["documentId", `String "doc"; "width", `Int 0;
          "height", `Int 600; "scrollX", `Int 0; "scrollY", `Int 0]]])

let suites =
  [ ( "browser screenshot"
    , [ Alcotest.test_case "browser screenshot reaches vision reader" `Quick test_browser_screenshot_reaches_vision_reader
      ; Alcotest.test_case "browser screenshot preserves space" `Quick test_browser_screenshot_preserves_space
      ; Alcotest.test_case "native browser screenshot artifact scope" `Quick test_native_browser_screenshot_artifact_scope
      ; Alcotest.test_case "workflow pictures reach the model" `Quick test_workflow_pictures_reach_the_model
      ; Alcotest.test_case "browser screenshot rejects invalid client" `Quick test_browser_screenshot_rejects_invalid_client
      ; Alcotest.test_case "browser screenshot rejects invalid observation" `Quick test_browser_screenshot_rejects_invalid_observation
      ; Alcotest.test_case "browser screenshot rejects bad pixels" `Quick test_browser_screenshot_rejects_bad_pixels
      ] )
  ]
