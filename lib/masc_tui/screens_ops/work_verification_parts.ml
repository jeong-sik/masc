open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let build_rejection_diff_rows ~(model : Model.t)
    (v : Wire_verification.verification_request) =
  let before, after = Work_store.verification_diff_text ~lang:model.lang v in
  Diff.rows ~before ~after |> Diff.number ~old_start:1 ~new_start:(Some 1)

let draw_evidence_checklist ?(scroll = 0) grid ~(rect : Rect.t)
    ~(theme : Theme.t) ~(model : Model.t) (v : Wire_verification.verification_request) =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let rows = Work_store.verification_evidence_rows v in
    let vis_h = Int.max 1 rect.h in
    let max_skip = Int.max 0 (List.length rows - vis_h) in
    let skip = Int.min max_skip (Int.max 0 scroll) in
    let y = ref rect.y in
    let bot = Rect.bottom rect in
    let warning msg =
      if !y < bot then begin
        ignore (Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:!y
          ~max_w:rect.w ~style:(Typography.status ~bg theme Theme.Status_attention) msg);
        incr y
      end
    in
    List.iter
      (function
        | Work_store.Required_artifact req ->
            if !y < bot then begin
              let st_g = Typography.anchor ~bg theme in
              let st_txt = Typography.primary ~bg theme in
              let tag =
                Printf.sprintf "%s %s: " (Glyph.to_utf8 Glyph.Separator_dot)
                  (Ops_common.say model ~ko:"필수" ~en:"Required")
              in
              let adv =
                Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:!y
                  ~max_w:rect.w ~style:st_g tag
              in
              ignore
                (Ops_common.put_line ~clip:rect grid ~x:(rect.x + adv) ~y:!y
                   ~max_w:(Int.max 0 (rect.w - adv))
                   ~style:st_txt req);
              incr y
            end
        | Work_store.Submitted_reference ev ->
            if !y < bot then begin
              let tag =
                Printf.sprintf "%s %s: "
                  (Glyph.to_utf8 Glyph.Separator_dot)
                  (Ops_common.say model ~ko:"증거" ~en:"Evidence")
              in
              let adv =
                Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:!y
                  ~max_w:rect.w
                  ~style:(Typography.status ~bg ~bold:true theme Theme.Status_active)
                  tag
              in
              ignore
                (Ops_common.put_line ~clip:rect grid ~x:(rect.x + adv) ~y:!y
                   ~max_w:(Int.max 0 (rect.w - adv))
                   ~style:(Typography.primary ~bg theme)
                   ev);
              incr y
            end
        | Work_store.Requirements_issue reason ->
            warning (Work_store.requirements_issue_text ~lang:model.lang reason)
        | Work_store.Submission_issue gap ->
            warning (Work_store.submission_gap_text ~lang:model.lang gap)
        | Work_store.Projection_issue err ->
            if !y < bot then begin
              Card.draw_left_rail ~bg ~tone:Theme.Status_critical grid
                ~x:rect.x ~y:!y ~h:1 ~theme;
              let line =
                Printf.sprintf "%s %s: %s"
                  (Glyph.to_utf8 Glyph.Live_failing)
                  (Ops_common.say model ~ko:"증거 오류" ~en:"Evidence Error")
                  err
              in
              ignore
                (Ops_common.put_line ~clip:rect grid ~x:(rect.x + 2) ~y:!y
                   ~max_w:(Int.max 0 (rect.w - 2))
                   ~style:
                     (Typography.status ~bg ~bold:true theme
                        Theme.Status_critical)
                   line);
              incr y
            end)
      (List.drop skip rows)

let verification_notice (model : Model.t) =
  List.nth_opt (Work_store.verification_read_notices model.work) 0
