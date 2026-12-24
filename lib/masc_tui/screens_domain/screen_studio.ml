open Masc_tui_core
open Masc_tui_ui
open Masc_tui_store

module H = Domain_helpers

let mode_badge lang = function
  | Tui_studio.Mode_normal ->
      Say.resolve lang (Say.make ~ko:"NORMAL" ~en:"NORMAL")
  | Tui_studio.Mode_perform ->
      Say.resolve lang (Say.make ~ko:"PERFORM(실시간 연주)" ~en:"PERFORM")
  | Tui_studio.Mode_command buf -> ":" ^ buf

let transport_badge lang = function
  | Tui_studio.Stopped ->
      Say.resolve lang (Say.make ~ko:"정지" ~en:"STOPPED")
  | Tui_studio.Playing ->
      Say.resolve lang (Say.make ~ko:"재생중" ~en:"PLAYING")
  | Tui_studio.Recording_take { take_id } ->
      Printf.sprintf "REC(%s)" take_id

let focus_badge lang = function
  | Tui_studio.Pane_sequencer ->
      Say.resolve lang (Say.make ~ko:"시퀀서" ~en:"Sequencer")
  | Tui_studio.Pane_guitar_tab ->
      Say.resolve lang (Say.make ~ko:"기타 탭" ~en:"Guitar Tab")
  | Tui_studio.Pane_arrangement ->
      Say.resolve lang (Say.make ~ko:"어레인지먼트" ~en:"Arrangement")

let render ~(studio : Tui_studio.state) ~(model : Model.t) ~cache ~(rect : Rect.t)
    grid =
  if not (Rect.is_empty rect) then begin
    let theme = Theme.of_preset model.theme_preset in
    let lang = model.lang in
    let bp = H.layout_bp ~model ~rect in
    let body = H.body_rect ~bp rect in
    let focused = Pane_focus.pane_focused model 0 in
    let subtitle =
      Printf.sprintf
        "%s · %d BPM · %s · %s"
        (mode_badge lang studio.mode)
        studio.bpm
        (transport_badge lang studio.transport)
        (focus_badge lang studio.focus)
    in
    let hotkey =
      Say.resolve
        lang
        (Say.make
           ~ko:"[Space] 재생 · [Tab] 패널 · [i] 연주 · [:commit] alphaTex 저장"
           ~en:"[Space] Play · [Tab] Pane · [i] Perform · [:commit] Commit alphaTex take")
    in
    let title =
      Say.resolve
        lang
        (Say.make ~ko:"Studio · DAW / MIDI / Guitar Tab" ~en:"Studio · DAW / MIDI / Guitar Tab")
    in
    let inner =
      Card.draw ~cache grid ~rect:body ~theme
        (H.card_spec ~focused ~subtitle ~hotkey title)
    in
    let content = H.pad_content ~bp inner in
    if not (Rect.is_empty content) then begin
      let seq_lines = Tui_studio.render_sequencer_grid studio in
      let tab_lines = Tui_studio.render_ascii_tab studio.tab_notes in
      let score_preview =
        Tui_studio.render_alphatex ~bpm:studio.bpm studio.tab_notes
        |> String.split_on_char '\n'
      in
      let takes_summary =
        match studio.committed_takes with
        | [] -> "Takes: 0"
        | takes ->
            Printf.sprintf "Takes: %d [%s]" (List.length takes)
              (String.concat ", " (List.rev takes))
      in
      let rows =
        [
          Printf.sprintf "Playhead Step: %02d/16  %s"
            (studio.playhead_step + 1) takes_summary;
        ]
        @ seq_lines
        @ [ "" ]
        @ tab_lines
        @ [ "" ]
        @ score_preview
      in
      List.iteri
        (fun idx line ->
          let y = content.y + idx in
          if y < Rect.bottom content then begin
            let row_rect = Rect.make ~x:content.x ~y ~w:content.w ~h:1 in
            ignore
              (H.put_clipped
                 ~grid
                 ~clip:row_rect
                 ~x:content.x
                 ~y
                 ~max_w:content.w
                 ~style:(H.row_text_style ~theme ~selected:(idx = 0) ~focused ~bg:theme.surface_1)
                 line)
          end)
        rows
    end
  end
