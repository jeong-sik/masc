open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let target_keeper_of_model (m : Model.t) =
  match Model.target_keeper m with
  | Some k -> k
  | None -> Drafts.target_keeper_key m.drafts

let display_target_keeper_of_model (m : Model.t) =
  match Model.target_keeper m with
  | Some k -> k
  | None -> Say.resolve m.lang (Say.make ~ko:"미선택" ~en:"none")

type sandbox_status = {
  tag : string;
  backend : string;
  label : string;
  state : string;
  glyph : Glyph.t option;
  tone : Theme.status_token;
}

let guest_presence_label ~lang = function
  | Sandboxes_graphql_t.Gp_probe_pending ->
      Say.resolve lang (Say.make ~ko:"확인 중" ~en:"probe pending")
  | Sandboxes_graphql_t.Gp_running ->
      Say.resolve lang (Say.make ~ko:"실행 중" ~en:"running")
  | Sandboxes_graphql_t.Gp_stopped ->
      Say.resolve lang (Say.make ~ko:"멈춤" ~en:"stopped")
  | Sandboxes_graphql_t.Gp_present ->
      Say.resolve lang (Say.make ~ko:"존재함" ~en:"present")
  | Sandboxes_graphql_t.Gp_absent ->
      Say.resolve lang (Say.make ~ko:"없음" ~en:"absent")
  | Sandboxes_graphql_t.Gp_unavailable ->
      Say.resolve lang (Say.make ~ko:"조회 불가" ~en:"unavailable")

let ssh_binding_label ~lang = function
  | Sandboxes_graphql_t.Sb_unbound ->
      Say.resolve lang (Say.make ~ko:"미연결" ~en:"unbound")
  | Sandboxes_graphql_t.Sb_endpoint_unknown ->
      Say.resolve lang (Say.make ~ko:"엔드포인트 모름" ~en:"endpoint unknown")
  | Sandboxes_graphql_t.Sb_catalog_unavailable ->
      Say.resolve lang (Say.make ~ko:"목록 조회 불가" ~en:"catalog unavailable")

let sandbox_status ~lang row =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let status ~tag ~backend ?(suffix = "") ?glyph tone state =
    { tag; backend; state; glyph; tone; label = backend ^ suffix }
  in
  let declared ~tag ~backend =
    status ~tag ~backend Theme.Status_historical (say ~ko:"선언됨" ~en:"declared")
  in
  let observed = function
  | Wire_infra.Sandbox_microvm g ->
      let glyph, tone =
        match g.presence with
        | Sandboxes_graphql_t.Gp_running -> Glyph.Live_healthy, Theme.Status_ok
        | Gp_probe_pending -> Glyph.Transport_reconnecting, Theme.Status_active
        | Gp_stopped | Gp_absent | Gp_present -> Glyph.Live_idle, Theme.Status_historical
        | Gp_unavailable -> Glyph.Missing_unreported, Theme.Status_attention
      in
      status ~tag:"vm" ~backend:g.backend ~glyph tone
        (guest_presence_label ~lang g.presence)
  | Wire_infra.Sandbox_ssh_keeper { pool; _ } ->
      let ssh = status ~tag:"ssh" ~backend:(Wire_keepers_roster.sandbox_profile_label Profile_remote_ssh) in
      (match pool.reachability with
       | Wire_infra.Ssh_reachable _ -> ssh ~glyph:Glyph.Live_healthy Theme.Status_ok (say ~ko:"연결 가능" ~en:"reachable")
       | Wire_infra.Ssh_unreachable _ -> ssh ~glyph:Glyph.Live_failing Theme.Status_critical (say ~ko:"연결 불가" ~en:"unreachable")
       | Wire_infra.Ssh_probe_pending ->
           ssh ~glyph:Glyph.Transport_reconnecting Theme.Status_active (say ~ko:"확인 중" ~en:"pending"))
  | Wire_infra.Sandbox_ssh_unbound u ->
      let state = ssh_binding_label ~lang u.binding_state in
      status ~tag:"ssh!" ~backend:u.backend ~suffix:(" (" ^ state ^ ")")
        ~glyph:Glyph.Warning_triangle Theme.Status_attention state
  | Wire_infra.Sandbox_docker d ->
      declared ~tag:"dkr" ~backend:d.backend
  in
  match row with
  | Infra_store.Reported entry -> observed entry
  | Infra_store.Retained entry ->
      let old = observed entry in
      let prev = say ~ko:"이전 기록" ~en:"previous" in
      { old with glyph = Some Glyph.Live_idle; tone = Theme.Status_historical;
        state = prev; label = old.label ^ " (" ^ prev ^ ")"; tag = old.tag ^ "?" }
  | Infra_store.Declared { profile; _ } ->
      let tag = match profile with
        | Wire_keepers_roster.Profile_microvm -> "vm"
        | Wire_keepers_roster.Profile_remote_ssh -> "ssh"
        | Wire_keepers_roster.Profile_docker -> "dkr"
        | Wire_keepers_roster.Profile_other s -> s
      in
      declared ~tag ~backend:(Wire_keepers_roster.sandbox_profile_label profile)

let sandbox_socket ~lang = function
  | Wire_infra.Socket_present _ ->
      Glyph.Live_healthy, Theme.Status_ok, Say.resolve lang (Say.make ~ko:"존재함" ~en:"present")
  | Wire_infra.Socket_absent _ ->
      Glyph.Live_idle, Theme.Status_historical, Say.resolve lang (Say.make ~ko:"없음" ~en:"absent")
  | Wire_infra.Socket_non_socket _ ->
      Glyph.Warning_triangle, Theme.Status_attention, Say.resolve lang (Say.make ~ko:"소켓 아님" ~en:"non-socket")
  | Wire_infra.Socket_unreadable _ ->
      Glyph.Live_failing, Theme.Status_critical, Say.resolve lang (Say.make ~ko:"읽기 불가" ~en:"unreadable")

let draw_sandbox_detail_notice grid ~(rect : Rect.t) ~theme ~lang ~keeper ~infra ~fallback =
  if Rect.is_empty rect then 0
  else
    let rows = Sandbox_inspection.notices ~keeper ~fallback infra in
    let height = Int.min rect.h (List.length rows) in
    let bg = Color.of_rgb theme.Theme.surface_1 in
    List.iteri
      (fun i (label, tone) ->
        if i < height then
          let fitted =
            Grapheme.truncate_to_width ~max_width:rect.w (Say.resolve lang label)
          in
          ignore
            (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:(rect.y + i)
               ~style:(Typography.status ~bg theme tone) fitted))
      rows;
    height

let voice_state_of_drafts (drafts : Drafts.t) =
  match drafts.voice with
  | Drafts.Voice_off | Drafts.Voice_error _ ->
      Composer.Voice_off
  | Drafts.Voice_recording { levels; elapsed_s; _ } ->
      Composer.Voice_recording { levels = Array.of_list levels; elapsed_s }
  | Drafts.Voice_transcribing -> Composer.Voice_transcribing

let popup_of_draft (m : Model.t) (_draft : Drafts.keeper_draft) =
  let to_item (c : Composer_popup.candidate) : Composer.popup_item =
    { Composer.trigger = c.trigger; label = c.label; detail = c.detail }
  in
  match Composer_popup.resolve m with
  | Composer_popup.Composer_popup_none -> Composer.Popup_none
  | Composer_popup.Composer_popup_slash { query; items; selected; _ } ->
      Composer.Popup_slash { query; items = List.map to_item items; selected }
  | Composer_popup.Composer_popup_mention { query; items; selected; _ } ->
      Composer.Popup_mention { query; items = List.map to_item items; selected }

let composer_state_of_model (m : Model.t) : Composer.state =
  let tk_opt = Model.target_keeper m in
  let lookup_keeper =
    match tk_opt with Some k -> k | None -> Drafts.target_keeper_key m.drafts
  in
  let target_keeper =
    match tk_opt with
    | Some k -> k
    | None -> Say.resolve m.lang (Say.make ~ko:"미선택" ~en:"none")
  in
  let draft = Drafts.current_draft m.drafts in
  let phase = Chat_live_phase.live_chat_phase ~model:m ~keeper:lookup_keeper in
  {
    Composer.target_keeper;
    draft = draft.text;
    cursor = draft.cursor;
    focused = Drafts.is_focused m.drafts;
    pending_tx = Chat_live_phase.composer_pending_tx_of_phase phase;
    voice = voice_state_of_drafts m.drafts;
    popup = popup_of_draft m draft;
    draft_count_other_keepers = Drafts.other_keepers_draft_count m.drafts;
    attachments = List.map Wire_attachment.format_chip draft.attachments;
    uploading_count = draft.uploading_count;
  }

let snapshot_age_str ~(model : Model.t) (obs_opt : Clock.Mono.t option) =
  match obs_opt with
  | None -> None
  | Some obs ->
      if Clock.Mono.equal obs Clock.Mono.zero then None
      else if Clock.Mono.compare model.freshness.last_mono obs >= 0 then
        let age_s = Clock.Mono.seconds_since model.freshness.last_mono ~since:obs in
        Some (Format_val.format_duration_s (Float.max 0.0 age_s))
      else None

let freshness_pill ~(model : Model.t) ~compact =
  let lang = model.lang in
  let mismatch =
    match model.server_identity.mismatch_state with
    | Model.Mismatch_none -> false
    | Model.Mismatch_recovering | Model.Mismatch_halted -> true
  in
  if mismatch then
    let lbl =
      Say.resolve lang
        (if compact then Say.make ~ko:"불일치" ~en:"MISMATCH"
         else Say.make ~ko:"작업 공간 불일치" ~en:"MISMATCH")
    in
    (Glyph.Transport_stale, lbl, Theme.Status_critical)
  else if model.freshness.server_offline then
    let lbl = Say.resolve lang (Say.make ~ko:"오프라인" ~en:"OFFLINE") in
    (Glyph.Live_idle, lbl, Theme.Status_critical)
  else
    let fleet_degraded_pill () =
      let lbl =
        Say.resolve lang
          (if compact then Say.make ~ko:"저하" ~en:"DEGR"
           else Say.make ~ko:"플릿 저하" ~en:"DEGRADED")
      in
      (Glyph.Transport_stale, lbl, Theme.Status_attention)
    in
    let is_degraded = Option.is_some model.fleet.fleet_degradation in
    match View_freshness.active_view_ssot_mode model with
    | Model.Live_sse { freshness; live_count; planned_count; _ } -> (
        match freshness with
        | Health.Disconnected _ ->
            let lbl = Say.resolve lang (Say.make ~ko:"오프라인" ~en:"OFFLINE") in
            (Glyph.Live_idle, lbl, Theme.Status_critical)
        | Health.Workspace_mismatch _ ->
            let lbl = Say.resolve lang (Say.make ~ko:"불일치" ~en:"MISMATCH") in
            (Glyph.Transport_stale, lbl, Theme.Status_critical)
        | Health.Live _ when is_degraded -> fleet_degraded_pill ()
        | Health.Live _ ->
            let lbl =
              if compact then Say.resolve lang (Say.make ~ko:"LIVE" ~en:"LIVE")
              else Printf.sprintf "LIVE SSE %d/%d" live_count planned_count
            in
            (Glyph.Live_healthy, lbl, Theme.Status_ok)
        | Health.Connecting ->
            let lbl =
              Say.resolve lang
                (if compact then Say.make ~ko:"연결" ~en:"SYNC"
                 else Say.make ~ko:"연결 중" ~en:"CONNECTING")
            in
            (Glyph.Transport_reconnecting, lbl, Theme.Status_active)
        | Health.Reconnecting { attempt; _ } ->
            let lbl =
              Say.resolve lang
                (if compact then Say.make ~ko:"재연결" ~en:"RECON"
                 else
                   Say.make
                     ~ko:(Printf.sprintf "재연결 #%d" attempt)
                     ~en:(Printf.sprintf "RECON #%d" attempt))
            in
            (Glyph.Transport_reconnecting, lbl, Theme.Status_attention)
        | Health.Stale { age_sec; _ } ->
            let lbl =
              if compact then Say.resolve lang (Say.make ~ko:"지연" ~en:"STALE")
              else
                Printf.sprintf "%s %s"
                  (Say.resolve lang (Say.make ~ko:"응답 지연" ~en:"STALE"))
                  (Format_val.format_duration_s age_sec)
            in
            (Glyph.Transport_stale, lbl, Theme.Status_attention))
    | Model.Synced_snapshot { observer; observed_at } -> (
        let age_suffix =
          match snapshot_age_str ~model observed_at with
          | Some a -> " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " ^ a
          | None -> ""
        in
        match observer with
        | Health.Disconnected _ ->
            let lbl = Say.resolve lang (Say.make ~ko:"오프라인" ~en:"OFFLINE") in
            (Glyph.Live_idle, lbl, Theme.Status_critical)
        | Health.Workspace_mismatch _ ->
            let lbl = Say.resolve lang (Say.make ~ko:"불일치" ~en:"MISMATCH") in
            (Glyph.Transport_stale, lbl, Theme.Status_critical)
        | Health.Live _ when is_degraded -> fleet_degraded_pill ()
        | Health.Live _ ->
            let lbl =
              if compact then Say.resolve lang (Say.make ~ko:"동기화" ~en:"SYNCED")
              else
                Say.resolve lang (Say.make ~ko:"동기화" ~en:"SYNCED") ^ age_suffix
            in
            (Glyph.Live_working, lbl, Theme.Status_active)
        | Health.Connecting ->
            let lbl =
              Say.resolve lang
                (if compact then Say.make ~ko:"연결" ~en:"SYNC"
                 else Say.make ~ko:"동기화 중" ~en:"SYNCING")
            in
            (Glyph.Transport_reconnecting, lbl, Theme.Status_active)
        | Health.Reconnecting { attempt; _ } ->
            let lbl =
              if compact then Say.resolve lang (Say.make ~ko:"재연결" ~en:"RECON")
              else
                Printf.sprintf "%s #%d"
                  (Say.resolve lang (Say.make ~ko:"재연결" ~en:"RECON"))
                  attempt
            in
            (Glyph.Transport_reconnecting, lbl, Theme.Status_attention)
        | Health.Stale { age_sec; _ } ->
            let lbl =
              if compact then Say.resolve lang (Say.make ~ko:"지연" ~en:"STALE")
              else
                Printf.sprintf "%s %s"
                  (Say.resolve lang (Say.make ~ko:"응답 지연" ~en:"SYNCED STALE"))
                  (Format_val.format_duration_s age_sec)
            in
            (Glyph.Transport_stale, lbl, Theme.Status_attention))
    | Model.Snapshot_only { observed_at } ->
        let label =
          if compact then Say.resolve lang (Say.make ~ko:"스냅샷" ~en:"SNAP")
          else Say.resolve lang (Say.make ~ko:"스냅샷" ~en:"SNAPSHOT")
        in
        let age = Option.to_list (snapshot_age_str ~model observed_at) in
        let lbl = String.concat " " ([label] @ age @ [Glyph.to_utf8 Glyph.Separator_dot; "r"]) in
        (Glyph.Live_idle, lbl, Theme.Status_historical)

let attention_kind_tag = function
  | Health.Pending_ask _ -> Say.make ~ko:"질문" ~en:"ASK"
  | Health.Held_tool_approval _ -> Say.make ~ko:"도구" ~en:"TOOL"
  | Health.Goal_confirmation _ -> Say.make ~ko:"목표" ~en:"GOAL"

let attention_kind_keeper = function
  | Health.Pending_ask { keeper; _ } | Health.Held_tool_approval { keeper; _ } ->
      Some keeper
  | Health.Goal_confirmation _ -> None

let unread_board_note board =
  let sources =
    match Observed.to_option board with
    | Some (feed : Wire_board.board_feed) -> feed.unreadable_sources
    | None -> []
  in
  let posts, counted =
    List.partition_map
      (function
        | Wire_board.Source_posts ->
            Either.Left
              (Say.make ~ko:"글이 빠졌을 수 있음" ~en:"Posts can be missing")
        | Wire_board.Source_comments ->
            Either.Right (Say.make ~ko:"댓글" ~en:"comments")
        | Wire_board.Source_votes ->
            Either.Right (Say.make ~ko:"투표" ~en:"votes")
        | Wire_board.Source_reactions ->
            Either.Right (Say.make ~ko:"반응" ~en:"reactions"))
      sources
  in
  let counts =
    if counted = [] then []
    else
      let names = Say.concat ~sep:", " counted in
      [
        Say.make
          ~ko:(names.Say.ko ^ " 수가 틀릴 수 있음")
          ~en:("Counts can be wrong: " ^ names.Say.en);
      ]
  in
  match posts @ counts with
  | [] -> None
  | notes -> Some (Say.concat ~sep:Typography.sep_dot notes)

let format_hhmm_with_offset ~tz_offset_sec ts =
  Format_val.format_hhmm_opt ~tz_offset_sec ts

let format_hhmm_utc ts = format_hhmm_with_offset ~tz_offset_sec:0 ts

let format_relative_age ~now_unix ~at_unix =
  if
    (not (Float.is_finite now_unix))
    || (not (Float.is_finite at_unix))
    || now_unix <= 0.0
    || at_unix <= 0.0
  then None
  else
    let diff = Float.max 0.0 (now_unix -. at_unix) in
    Some (Format_val.format_duration_s diff)

let format_milli_candles raw =
  let trimmed = String.trim raw in
  match float_of_string_opt trimmed with
  | Some v when Float.is_finite v ->
      Format_val.format_value Format_val.Candles (v /. 1000.0)
  | Some _ | None ->
      if String.equal trimmed "" then Glyph.to_utf8 Glyph.Missing_absent
      else trimmed ^ " C"

let draw_pill ?clip grid ~x ~y ~fg ~bg ?(bold = false) text =
  if String.length text = 0 then 0
  else
    let attrs = if bold then Attr.bold else Attr.none in
    let style = Style.make ~fg ~bg ~attrs () in
    let padded = " " ^ text ^ " " in
    Cell_grid.put_text ?clip grid ~x ~y ~style padded

let extract_embedded_json = Detail_text.extract_embedded_json

let redact_plain_text_secrets = Chat_secrets.scrub_secrets_in_text

let string_of_transport_error ~lang = function
  | Health.Connect_refused ->
      Say.resolve lang (Say.make ~ko:"연결할 수 없음 (서버 중지)" ~en:"Connection refused (server stopped)")
  | Health.Timeout ->
      Say.resolve lang (Say.make ~ko:"요청 시간 초과" ~en:"Request timed out")
  | Health.Timeout_detail { phase; after_sec; path } ->
      Say.resolve lang (Health.timeout_detail_say ~phase ~after_sec ~path)
  | Health.Http_status code ->
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "HTTP 오류 (%d)" code)
           ~en:(Printf.sprintf "HTTP error (%d)" code))
  | Health.Stream_eof ->
      Say.resolve lang (Say.make ~ko:"SSE 스트림 종료됨" ~en:"SSE stream closed (EOF)")
  | Health.Protocol_error msg ->
      Say.resolve lang
        (Say.make
           ~ko:("프로토콜 오류: " ^ msg)
           ~en:("Protocol error: " ^ msg))
  | Health.Other_io msg ->
      Say.resolve lang
        (Say.make ~ko:("I/O 오류: " ^ msg) ~en:("I/O error: " ^ msg))

let draw_locked_panel grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~(title : Say.t) ~(reason : Rbac.deny_reason) =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let title_s = Say.resolve lang title in
    let badge_text =
      Say.resolve lang (Say.make ~ko:"제한됨" ~en:"LOCKED")
    in
    let inner =
      Card.draw ~cache grid ~rect ~theme
        {
          (Card.default_spec ~title:title_s) with
          badge =
            Some
              {
                glyph = Some Glyph.Locked;
                text = badge_text;
                tone = Some Theme.Status_attention;
              };
          focused = true;
          elevated = false;
        }
    in
    if not (Rect.is_empty inner) then begin
      let bg = Color.of_rgb theme.surface_1 in
      let attn_st =
        Typography.status ~bg ~bold:true theme Theme.Status_attention
      in
      let pri_st = Typography.primary ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let session_s =
        Say.resolve lang (Rbac.session_badge ~compact:false model.auth_session)
      in
      let actor_suffix =
        match model.auth_session with
        | Rbac.Signed_in { principal; _ } ->
            Printf.sprintf " (%s:%s)"
              (Rbac.principal_kind_to_string principal.kind)
              principal.id
        | Rbac.Probing_health
        | Rbac.Probing_identity _
        | Rbac.Signed_out _
        | Rbac.Auth_unavailable _ ->
            ""
      in
      let session_line =
        Say.resolve lang
          (Say.make
             ~ko:("현재 세션: " ^ session_s ^ actor_suffix)
             ~en:("Current session: " ^ session_s ^ actor_suffix))
      in
      let hint_line =
        match reason with
        | Rbac.Pat_cannot_admin ->
            Say.resolve lang
              (Say.make
                 ~ko:"PAT 토큰은 관리자 권한을 가질 수 없습니다. 로컬 운영자 세션 또는 웹 콘솔 브라우저 세션에서 관리자 작업을 수행하세요."
                 ~en:"PAT credentials cannot hold admin permissions. Use a local operator session or browser admin session.")
        | Rbac.Session_credential_required ->
            Say.resolve lang
              (Say.make
                 ~ko:"실시간 옵저버 이벤트 스트림은 세션 쿠키가 필요합니다 ([f]로 로컬 세션 복원)."
                 ~en:"Live observer SSE requires a session cookie (press [f] to reload local session).")
        | Rbac.Requires_admin ->
            Say.resolve lang
              (Say.make
                 ~ko:"관리자 세션으로 연결하거나 [1-5]의 허용된 작업 공간을 사용하세요."
                 ~en:"Connect with an admin session or switch to an allowed workspace ([1-5]).")
        | Rbac.Probing_auth
        | Rbac.Auth_required _
        | Rbac.Human_credential_required
        | Rbac.Answered_by_another
        | Rbac.Requires_worker_or_admin ->
            Say.resolve lang
              (Say.make ~ko:"[r] 세션 다시 확인 · [?] 허용된 단축키 보기"
                 ~en:"[r] Re-check session · [?] View allowed keybindings")
      in
      let lines =
        [
          (attn_st, Glyph.to_utf8 Glyph.Locked ^ " " ^ Say.resolve lang (Rbac.deny_reason_say reason));
          (pri_st, session_line);
          (whisper_st, "");
          (whisper_st, hint_line);
        ]
      in
      let pad_x = if inner.w >= 48 then 2 else 1 in
      let body = Card.pad_inner ~pad_x inner in
      if not (Rect.is_empty body) then begin
        let rail_h = Int.min (List.length lines) body.h in
        if rail_h > 0 then
          Card.draw_left_rail ~bg
            ~color:(Theme.status_color theme Theme.Status_attention)
            grid ~x:body.x ~y:body.y ~h:rail_h ~theme;
        let text_x = body.x + 2 in
        let text_w = Int.max 0 (body.w - 2) in
        List.iteri
          (fun idx (st, txt) ->
            let y = body.y + idx in
            if y < Rect.bottom body && text_w > 0 then
              let row_clip = Rect.make ~x:text_x ~y ~w:text_w ~h:1 in
              ignore
                (Cell_grid.put_text ~clip:row_clip grid ~x:text_x ~y ~style:st
                   (Grapheme.truncate_to_width ~max_width:text_w txt)))
          lines
      end
    end

let small_int_lut = Array.init 100 Int.to_string

let[@inline] int_s n =
  if n >= 0 && n < 100 then Array.unsafe_get small_int_lut n
  else Int.to_string n

let sep_dot_space = Glyph.to_utf8 Glyph.Separator_dot ^ " "

let put_left_right grid ~(clip : Rect.t) ~y ~left_text ~left_style ~right_text
    ~right_style =
  if clip.w <= 0 then ()
  else
    let nat_r =
      if String.equal right_text "" then 0
      else Grapheme.display_width right_text
    in
    let rw =
      if nat_r = 0 then 0
      else Int.min (Int.max (clip.w / 2) (clip.w * 3 / 5)) nat_r
    in
    let left_max =
      if rw > 0 then Int.max 0 (clip.w - rw - 1) else clip.w
    in
    let adv =
      if left_max > 0 then
        Cell_grid.put_text ~clip grid ~x:clip.x ~y ~style:left_style
          (Grapheme.truncate_to_width ~max_width:left_max left_text)
      else 0
    in
    if rw > 0 then begin
      let fit_r, fw =
        if nat_r <= rw then (right_text, nat_r)
        else
          let f = Grapheme.truncate_to_width ~max_width:rw right_text in
          (f, Grapheme.display_width f)
      in
      let rx = Rect.right clip - fw in
      if rx >= clip.x + adv + 1 then
        ignore (Cell_grid.put_text ~clip grid ~x:rx ~y ~style:right_style fit_r)
    end
