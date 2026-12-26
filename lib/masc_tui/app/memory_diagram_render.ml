open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_term

let combine_fallback_note primary extra =
  match extra with
  | Some detail when not (String.equal (String.trim detail) "") ->
      primary ^ " · " ^ detail
  | Some _ | None -> primary

let render_memory_diagram_payload ?run_pele ?(theme_preset = Theme.Midnight)
    ~(probe : Probe.observation) ~term_program ~(palette : Palette.t option)
    ~keeper ~kind ~mode ~ko ~tz_offset_sec ~now_unix ~max_width ~chart () :
    Knowledge_state.memory_diagram_payload =
  let render_mermaid () =
    Memory_diagram.render_mermaid_fallback ~tz_offset_sec ~ko ~now:now_unix
      ~max_width ~kind chart
  in
  let render_tree () =
    Memory_diagram.render_tree_lines ~tz_offset_sec ~ko ~now:now_unix
      ~keeper_name:keeper ~max_width chart
    |> List.map (fun (ln : Masc_tui_ui.Memory_tree.line) -> ln.text)
  in
  match mode with
  | Knowledge_state.Diagram_mode_mermaid ->
      let lines, note = render_mermaid () in
      Knowledge_state.Diagram_text { lines; note }
  | Knowledge_state.Diagram_mode_tree ->
      Knowledge_state.Diagram_text { lines = render_tree (); note = None }
  | Knowledge_state.Diagram_mode_auto -> (
      let proto =
        Graphics.protocol_of_probe ~graphics:probe.graphics ~term_program
      in
      let graphics_supported =
        not (Graphics.equal_graphics_protocol proto Graphics.Unsupported_protocol)
      in
      let now_ms =
        if Float.is_finite now_unix && now_unix > 0.0 then
          Int64.of_float (now_unix *. 1000.0)
        else 0L
      in
      let effective_palette =
        match palette with
        | Some p -> p
        | None -> Palette.of_theme (Theme.of_preset theme_preset)
      in
      let run_scene scene =
        match run_pele with
        | Some f -> f scene
        | None -> Error "Pele runner unavailable"
      in
      let render_pele_scene ~format ~format_label ~scene_width ~font_size ~input
          ~fallback_lines ~fallback_note ~fallback_ko ~fallback_en =
        if not graphics_supported then
          let reason =
            if ko then Printf.sprintf "그래픽 미지원 터미널 · %s" fallback_ko
            else Printf.sprintf "Terminal graphics unsupported · %s" fallback_en
          in
          Knowledge_state.Diagram_text
            {
              lines = fallback_lines;
              note = Some (combine_fallback_note reason fallback_note);
            }
        else
          let colors = Some (Pele.colors_of_palette effective_palette) in
          let scene =
            Pele.scene ~format ~max_width:scene_width ~font_size ~now_ms ~colors
              input
          in
          match run_scene scene with
          | Ok png -> (
              match Memory_diagram.parse_png_dimensions png with
              | Some _ as pixel_size ->
                  Knowledge_state.Diagram_pele_png
                    { png; pixel_size; format_label; fallback_lines }
              | None ->
                  let reason =
                    if ko then
                      Printf.sprintf "Pele PNG 헤더 손상 · %s" fallback_ko
                    else
                      Printf.sprintf "Invalid Pele PNG header · %s" fallback_en
                  in
                  Knowledge_state.Diagram_text
                    {
                      lines = fallback_lines;
                      note = Some (combine_fallback_note reason fallback_note);
                    })
          | Error err ->
              let reason =
                if ko then
                  Printf.sprintf "Pele 불가 (%s) · %s" err fallback_ko
                else
                  Printf.sprintf "Pele unavailable (%s) · %s" err fallback_en
              in
              Knowledge_state.Diagram_text
                {
                  lines = fallback_lines;
                  note = Some (combine_fallback_note reason fallback_note);
                }
      in
      match chart with
      | Masc_tui_ui.Memory_lineage.Single_lineage lineage -> (
          match kind with
          | Knowledge_state.Diagram_pele_card ->
              let fallback_lines, mermaid_note = render_mermaid () in
              let input =
                Masc_tui_ui.Memory_lineage.transition_svg ~tz_offset_sec ~ko
                  ~now:now_unix ~palette:effective_palette lineage
              in
              render_pele_scene ~format:Pele.Svg ~format_label:"Pele SVG"
                ~scene_width:1240 ~font_size:15 ~input ~fallback_lines
                ~fallback_note:mermaid_note ~fallback_ko:"Mermaid 텍스트 폴백"
                ~fallback_en:"Mermaid fallback"
          | Knowledge_state.Diagram_formation_tree
          | Knowledge_state.Diagram_category_graph
          | Knowledge_state.Diagram_merge_pipeline
          | Knowledge_state.Diagram_merge_metrics
          | Knowledge_state.Diagram_world_graph ->
              let tree_lines = render_tree () in
              let input =
                Masc_tui_ui.Memory_lineage.formation_graph_json ~tz_offset_sec
                  ~ko ~now:now_unix ~palette:effective_palette
                  ~keeper_name:keeper lineage
              in
              render_pele_scene ~format:Pele.Graph ~format_label:"Pele Graph"
                ~scene_width:1400 ~font_size:14 ~input
                ~fallback_lines:tree_lines ~fallback_note:None
                ~fallback_ko:"형성 트리 텍스트 폴백"
                ~fallback_en:"Formation tree fallback")
      | Masc_tui_ui.Memory_lineage.Category_graph cg ->
          let tree_lines = render_tree () in
          let input =
            Masc_tui_ui.Memory_lineage.category_graph_json ~tz_offset_sec ~ko
              ~now:now_unix ~palette:effective_palette cg
          in
          render_pele_scene ~format:Pele.Graph ~format_label:"Pele Graph"
            ~scene_width:1400 ~font_size:14 ~input ~fallback_lines:tree_lines
            ~fallback_note:None ~fallback_ko:"카테고리 트리 텍스트 폴백"
            ~fallback_en:"Category tree fallback"
      | Masc_tui_ui.Memory_lineage.Merge_pipeline mg ->
          let tree_lines = render_tree () in
          let input =
            Masc_tui_ui.Memory_lineage.merge_pipeline_json ~tz_offset_sec ~ko
              ~now:now_unix ~palette:effective_palette mg
          in
          render_pele_scene ~format:Pele.Graph ~format_label:"Pele Graph"
            ~scene_width:1400 ~font_size:14 ~input ~fallback_lines:tree_lines
            ~fallback_note:None ~fallback_ko:"병합 트리 텍스트 폴백"
            ~fallback_en:"Merge tree fallback"
      | Masc_tui_ui.Memory_lineage.Merge_metrics_chart mc ->
          let tree_lines = render_tree () in
          let input =
            Masc_tui_ui.Memory_lineage.merge_metrics_chart_json ~ko mc
          in
          render_pele_scene ~format:Pele.Chart ~format_label:"Pele Chart"
            ~scene_width:1280 ~font_size:14 ~input ~fallback_lines:tree_lines
            ~fallback_note:None ~fallback_ko:"지표 요약 텍스트 폴백"
            ~fallback_en:"Metrics text fallback"
      | Masc_tui_ui.Memory_lineage.World_graph wg ->
          let tree_lines = render_tree () in
          let input =
            Masc_tui_ui.Memory_lineage.world_graph_json ~ko
              ~palette:effective_palette wg
          in
          render_pele_scene ~format:Pele.Graph ~format_label:"Pele Graph"
            ~scene_width:1400 ~font_size:14 ~input ~fallback_lines:tree_lines
            ~fallback_note:None ~fallback_ko:"월드 트리 텍스트 폴백"
            ~fallback_en:"World tree fallback")

let cancel_active_memory_diagram t =
  match Atomic.exchange t.Executor_state.active_memory_diagram_cancel None with
  | Some flag -> Atomic.set flag true
  | None -> ()

let execute_render_memory_diagram t ~epoch ~request_id ~keeper ~event_identity
    ~kind ~mode ~theme_preset ~ko ~tz_offset_sec ~now_unix ~max_width
    ~pele_timeout_s ~chart =
  if Atomic.get t.Executor_state.closed then cancel_active_memory_diagram t
  else
    let cancel_flag = Atomic.make false in
    let slot = Some cancel_flag in
    (match Atomic.exchange t.Executor_state.active_memory_diagram_cancel slot with
    | Some prev -> Atomic.set prev true
    | None -> ());
    let is_cancelled () = Atomic.get cancel_flag || Atomic.get t.Executor_state.closed in
    let report_phase phase =
      if not (is_cancelled ()) then
        Ui_bus.publish_snapshot t.Executor_state.bus ~key:(Executor_bus.Key_memory_diagram (epoch, request_id))
          (Msg.Memory_diagram_progressed { epoch; request_id; phase })
    in
    let on_progress = function
      | Pele.Preparing -> report_phase Knowledge_state.Preparing_image
      | Pele.Loading_fonts -> report_phase Knowledge_state.Loading_fonts
      | Pele.Rasterizing -> report_phase Knowledge_state.Rasterizing
    in
    let probe = Probe.current_observation () in
    let term_program =
      Graphics.effective_term_program ~getenv:Sys.getenv_opt
    in
    let palette =
      match Palette.current () with
      | Some _ as p -> p
      | None -> probe.palette
    in
    Executor_state.fork_safe t (fun () ->
        let release_slot () =
          ignore
            (Atomic.compare_and_set t.Executor_state.active_memory_diagram_cancel slot None
              : bool)
        in
        Fun.protect ~finally:release_slot (fun () ->
            Eio.Fiber.yield ();
            if not (is_cancelled ()) then begin
              let done_p, done_u = Eio.Promise.create () in
              let result_ref = ref None in
              Eio.Fiber.both
                (fun () ->
                  try Eio.Promise.await done_p
                  with Eio.Cancel.Cancelled _ as ex ->
                    Atomic.set cancel_flag true;
                    raise ex)
                (fun () ->
                  Fun.protect
                    ~finally:(fun () -> Eio.Promise.resolve done_u ())
                    (fun () ->
                      let res =
                        match mode with
                        | Knowledge_state.Diagram_mode_mermaid
                        | Knowledge_state.Diagram_mode_tree ->
                            (* Pure-OCaml diagram rendering: run on Worker_pool
                               rather than a Domain 0 systhread so it never
                               contends for Domain 0's runtime lock. *)
                            Worker_pool.submit_cpu t.Executor_state.worker
                              ~name:"tui_memory_diagram_text" (fun () ->
                                if is_cancelled () then
                                  Error "diagram render cancelled"
                                else
                                  try
                                    Ok
                                      (render_memory_diagram_payload
                                         ~theme_preset ~probe ~term_program
                                         ~palette ~keeper ~kind ~mode ~ko
                                         ~tz_offset_sec ~now_unix ~max_width
                                         ~chart ())
                                  with
                                  | Eio.Cancel.Cancelled _ as ex -> raise ex
                                  | ex -> Error (Printexc.to_string ex))
                        | Knowledge_state.Diagram_mode_auto ->
                            Eio_unix.run_in_systhread (fun () ->
                                if is_cancelled () then Error "Pele was cancelled"
                                else
                                  try
                                    let run_pele scene =
                                      if is_cancelled () then
                                        Error "Pele was cancelled"
                                      else
                                        let () = report_phase Knowledge_state.Starting_renderer in
                                        let cache_dir =
                                          Pele.cache_dir
                                            ~base_path:
                                              (Result.to_option t.Executor_state.cli.base_path)
                                        in
                                        Pele.render ~cache_dir
                                          ~timeout_s:pele_timeout_s
                                          ~on_progress
                                          ~cancelled:is_cancelled scene
                                    in
                                    Ok
                                      (render_memory_diagram_payload ~run_pele
                                         ~theme_preset ~probe ~term_program
                                         ~palette ~keeper ~kind ~mode ~ko
                                         ~tz_offset_sec ~now_unix ~max_width
                                         ~chart ())
                                  with
                                  | Eio.Cancel.Cancelled _ as ex -> raise ex
                                  | ex -> Error (Printexc.to_string ex))
                      in
                      result_ref := Some res));
              if not (is_cancelled ()) then
                match !result_ref with
                | Some result ->
                    Ui_bus.publish_stream_receipt t.Executor_state.bus
                      (Msg.Memory_diagram_rendered
                         {
                           epoch;
                           request_id;
                           keeper;
                           event_identity;
                           kind;
                           mode;
                           result;
                         })
                | None -> ()
            end))
