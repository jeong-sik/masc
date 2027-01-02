open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

let put_line ~clip grid ~x ~y ~max_w ~style text =
  if max_w <= 0 then ()
  else
    let clean = Text_util.sanitize_single_line text in
    let fitted = Grapheme.truncate_to_width ~max_width:max_w clean in
    ignore (Cell_grid.put_text ~clip grid ~x ~y ~style fitted)

let card_spec (model : Model.t) (view : Pulse_scorecard.reliability_view) :
    Card.spec =
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  let title = say ~ko:"신뢰성 스코어카드" ~en:"Reliability Scorecard" in
  let subtitle, badge =
    match view with
    | Pulse_scorecard.Reliability_loading ->
        ( None
        , Some
            {
              Card.glyph = Some Glyph.Transport_reconnecting;
              text = say ~ko:"조회 중" ~en:"Loading";
              tone = Some Theme.Status_active;
            } )
    | Pulse_scorecard.Reliability_unreported -> (None, None)
    | Pulse_scorecard.Reliability_failed _ ->
        ( None
        , Some
            {
              Card.glyph = Some Glyph.Warning_triangle;
              text = say ~ko:"조회 오류" ~en:"Error";
              tone = Some Theme.Status_critical;
            } )
    | Pulse_scorecard.Reliability_unavailable ->
        ( None
        , Some
            {
              Card.glyph = Some Glyph.Missing_absent;
              text = "UNAVAILABLE";
              tone = Some Theme.Status_attention;
            } )
    | Pulse_scorecard.Reliability_available { view = av; stale } ->
        let subtitle = Option.map Text_util.sanitize_single_line av.campaign_id in
        let badge =
          if av.has_any_safety_violation then
            Some
              {
                Card.glyph = Some Glyph.Warning_triangle;
                text = say ~ko:"안전 위반" ~en:"Safety Alert";
                tone = Some Theme.Status_critical;
              }
          else if stale then
            Some
              {
                Card.glyph = Some Glyph.Transport_stale;
                text = say ~ko:"갱신 필요" ~en:"Stale";
                tone = Some Theme.Status_attention;
              }
          else
            Some
              {
                Card.glyph = Some Glyph.Check_mark;
                text = "AVAILABLE";
                tone = Some Theme.Status_ok;
              }
        in
        (subtitle, badge)
  in
  { (Card.default_spec ~title) with subtitle; badge; focused = false }

let draw_tier_block grid ~(content : Rect.t) ~theme ~bg ~(model : Model.t) ~y
    ~bot (tier_view : Pulse_scorecard.reliability_tier_view) =
  if !y >= bot then ()
  else
    let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
    let fmt = Pulse_scorecard.format_reliability_rate ~ascii:false in
    match tier_view with
    | Pulse_scorecard.Tier_absent kind ->
        let label =
          Say.resolve model.lang (Pulse_scorecard.reliability_tier_label kind)
        in
        let line =
          Printf.sprintf "%s %s %s" label (Glyph.to_utf8 Glyph.Separator_dot)
            (say
               ~ko:("미보고 (" ^ Glyph.to_utf8 Glyph.Missing_absent ^ ")")
               ~en:("not reported (" ^ Glyph.to_utf8 Glyph.Missing_absent ^ ")"))
        in
        put_line ~clip:content grid ~x:content.x ~y:!y ~max_w:content.w
          ~style:(Typography.whisper ~bg theme) line;
        incr y
    | Pulse_scorecard.Tier_present tier ->
        let label =
          Say.resolve model.lang
            (Pulse_scorecard.reliability_tier_label tier.kind)
        in
        let rate_s = fmt tier.run_pass_rate in
        let unscored_s =
          if tier.unscored_episodes > 0 then
            Printf.sprintf " (+%d unscored)" tier.unscored_episodes
          else ""
        in
        let safety_s =
          if tier.has_safety_violation then
            Printf.sprintf "%s safety %d/%d"
              (Glyph.to_utf8 Glyph.Warning_triangle) tier.safety_violations
              tier.safety_measured
          else Printf.sprintf "safety 0/%d" tier.safety_measured
        in
        let sep = " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " in
        let summary_line =
          Printf.sprintf "[%s] pass=%s%s%d/%d%s%ssuites=%d%s%s" label rate_s sep
            tier.passed tier.scored_episodes unscored_s sep tier.suites_count
            sep safety_s
        in
        let summary_style =
          if tier.has_safety_violation then
            Typography.status ~bg ~bold:true theme Theme.Status_critical
          else Typography.anchor ~bg theme
        in
        put_line ~clip:content grid ~x:content.x ~y:!y ~max_w:content.w
          ~style:summary_style summary_line;
        incr y;
        let rec draw_cohorts = function
          | [] -> ()
          | _ :: _ when !y >= bot -> ()
          | (c : Pulse_scorecard.reliability_cohort_row) :: rest ->
              let row_line =
                Printf.sprintf "  %s p@1=%s p@k=%s p^k=%s"
                  (Pulse_scorecard.format_cohort_identity c)
                  (fmt c.pass_at_1) (fmt c.pass_at_k) (fmt c.pass_hat_k)
              in
              put_line ~clip:content grid ~x:content.x ~y:!y ~max_w:content.w
                ~style:(Typography.primary ~bg theme) row_line;
              incr y;
              draw_cohorts rest
        in
        draw_cohorts tier.cohorts

let tier_desired_rows = function
  | Pulse_scorecard.Tier_absent _ -> 1
  | Pulse_scorecard.Tier_present tier -> 1 + List.length tier.cohorts

let compact_tier_tag ~prefix = function
  | Pulse_scorecard.Tier_absent _ ->
      prefix ^ ":" ^ Glyph.to_utf8 Glyph.Missing_absent
  | Pulse_scorecard.Tier_present tier ->
      let rate = Pulse_scorecard.format_reliability_rate ~ascii:false tier.run_pass_rate in
      if tier.has_safety_violation then
        Printf.sprintf "%s:%s %s%d" prefix rate
          (Glyph.to_utf8 Glyph.Warning_triangle) tier.safety_violations
      else Printf.sprintf "%s:%s" prefix rate

let render_compact_strip grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) (view : Pulse_scorecard.reliability_view) =
  let bg = Color.of_rgb theme.surface_1 in
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  let tone, text =
    match view with
    | Pulse_scorecard.Reliability_loading ->
        ( Theme.Status_active
        , Glyph.to_utf8 Glyph.Transport_reconnecting
          ^ " "
          ^ say ~ko:"신뢰성 조회 중..." ~en:"Reliability loading..." )
    | Pulse_scorecard.Reliability_unreported ->
        ( Theme.Status_historical
        , Glyph.to_utf8 Glyph.Missing_unreported
          ^ " "
          ^ say ~ko:"신뢰성 미관측" ~en:"Reliability unreported" )
    | Pulse_scorecard.Reliability_failed { reason; _ } ->
        ( Theme.Status_critical
        , Glyph.to_utf8 Glyph.Warning_triangle
          ^ " "
          ^ Text_util.sanitize_single_line reason )
    | Pulse_scorecard.Reliability_unavailable ->
        ( Theme.Status_attention
        , Glyph.to_utf8 Glyph.Missing_absent
          ^ " "
          ^ say ~ko:"신뢰성 UNAVAILABLE" ~en:"Reliability UNAVAILABLE" )
    | Pulse_scorecard.Reliability_available { view = av; _ } ->
        let sep = " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " in
        let summary =
          compact_tier_tag ~prefix:"ext" av.official_external
          ^ sep
          ^ compact_tier_tag ~prefix:"smk" av.internal_smoke
        in
        if av.has_any_safety_violation then
          let prefix =
            if rect.w > 48 then
              Glyph.to_utf8 Glyph.Warning_triangle
              ^ " "
              ^ say ~ko:"안전위반 " ~en:"Safety "
            else
              Glyph.to_utf8 Glyph.Warning_triangle
              ^ " "
              ^ say ~ko:"위반 " ~en:"saf "
          in
          (Theme.Status_critical, prefix ^ summary)
        else
          ( Theme.Status_ok
          , Glyph.to_utf8 Glyph.Check_mark ^ " " ^ summary )
  in
  let style = Typography.status ~bg ~bold:true theme tone in
  Cell_grid.fill_rect ~clip:rect grid ~rect ~style ();
  Card.draw_left_rail ~bg ~tone grid ~x:rect.x ~y:rect.y ~h:rect.h ~theme;
  let content = Rect.inset ~left:2 ~right:1 rect in
  put_line ~clip:content grid ~x:content.x ~y:rect.y ~max_w:content.w ~style text

let render_reliability_panel grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~bp =
  if Rect.is_empty rect || rect.h < 1 || rect.w < 12 then ()
  else
    let view = Pulse_scorecard.reliability_scorecard_view model in
    if rect.h < 3 then render_compact_strip grid ~rect ~theme ~model view
    else
      let bg = Color.of_rgb theme.surface_1 in
      let spec = card_spec model view in
      let inner = Card.draw ~cache grid ~rect ~theme spec in
      let pad_x = Layout.card_pad_x bp in
      let content = Card.pad_inner ~pad_x inner in
      if not (Rect.is_empty content) then
        let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
        let y = ref content.y and bot = Rect.bottom content in
        match view with
        | Pulse_scorecard.Reliability_loading ->
            let msg =
              Glyph.to_utf8 Glyph.Transport_reconnecting
              ^ " "
              ^ say ~ko:"신뢰성 스코어카드 불러오는 중..."
                  ~en:"Loading reliability scorecard..."
            in
            put_line ~clip:content grid ~x:content.x ~y:!y ~max_w:content.w
              ~style:(Typography.whisper ~bg theme) msg
        | Pulse_scorecard.Reliability_unreported ->
            let msg =
              Glyph.to_utf8 Glyph.Missing_unreported
              ^ " "
              ^ say ~ko:"신뢰성 스코어카드 미관측"
                  ~en:"Reliability scorecard not yet observed"
            in
            put_line ~clip:content grid ~x:content.x ~y:!y ~max_w:content.w
              ~style:(Typography.whisper ~bg theme) msg
        | Pulse_scorecard.Reliability_failed { reason; _ } ->
            let msg =
              Glyph.to_utf8 Glyph.Warning_triangle
              ^ " "
              ^ Text_util.sanitize_single_line reason
            in
            put_line ~clip:content grid ~x:content.x ~y:!y ~max_w:content.w
              ~style:(Typography.status ~bg theme Theme.Status_critical) msg
        | Pulse_scorecard.Reliability_unavailable ->
            let msg =
              Glyph.to_utf8 Glyph.Missing_absent
              ^ " "
              ^ say ~ko:"UNAVAILABLE · 신뢰성 스코어카드 없음"
                  ~en:"UNAVAILABLE · No reliability scorecard available"
            in
            put_line ~clip:content grid ~x:content.x ~y:!y ~max_w:content.w
              ~style:(Typography.status ~bg theme Theme.Status_attention) msg
        | Pulse_scorecard.Reliability_available { view = av; _ } ->
            let avail = Int.max 0 (bot - !y) in
            let with_hairline = avail >= 4 in
            let smoke_need = tier_desired_rows av.internal_smoke in
            let smoke_reserve =
              Int.min smoke_need (Int.max 1 (avail / 2))
            in
            let official_bot =
              Int.max (!y + 1)
                (bot - smoke_reserve - if with_hairline then 1 else 0)
            in
            draw_tier_block grid ~content ~theme ~bg ~model ~y ~bot:official_bot
              av.official_external;
            if with_hairline && !y < bot - 1 then begin
              Card.draw_hairline ~pad_x:0 ~bg grid ~rect:content ~y:!y ~theme;
              incr y
            end;
            draw_tier_block grid ~content ~theme ~bg ~model ~y ~bot
              av.internal_smoke
