open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let mode_label ~(lang : Say.lang) (session : Rbac.auth_session) =
  match session with
  | Rbac.Probing_health | Rbac.Probing_identity _ ->
      Say.resolve lang (Say.make ~ko:"확인 중 (Probing)" ~en:"Probing")
  | Rbac.Signed_in _ | Rbac.Signed_out _ | Rbac.Auth_unavailable _ ->
      Say.resolve lang (Say.make ~ko:"계정 인증 (RBAC)" ~en:"Account RBAC")

let token_source_label ~(lang : Say.lang) = function
  | Account_store.Token_startup_default ->
      Say.resolve lang
        (Say.make ~ko:"시작 기본값 ($MASC_TOKEN / local-operator.session)"
           ~en:"startup default ($MASC_TOKEN / local-operator.session)")
  | Account_store.Token_runtime_set ->
      Say.resolve lang
        (Say.make ~ko:"런타임 설정됨 (마스킹)" ~en:"runtime override (masked)")
  | Account_store.Token_runtime_cleared ->
      Say.resolve lang (Say.make ~ko:"런타임 해제됨 (없음)" ~en:"runtime cleared (none)")

let put_clipped grid ~clip ~x ~y ~style text =
  let max_width = Int.max 0 (Rect.right clip - x) in
  if max_width <= 0 || y < clip.y || y >= Rect.bottom clip then 0
  else
    Cell_grid.put_text ~clip grid ~x ~y ~style
      (Grapheme.truncate_to_width ~max_width text)

let put_kv grid ~clip ~x ~y ~key_st ~val_st ~key value =
  let adv = put_clipped grid ~clip ~x ~y ~style:key_st (key ^ ": ") in
  let adv2 = put_clipped grid ~clip ~x:(x + adv) ~y ~style:val_st value in
  adv + adv2

let format_integration_line ~lang (it : Wire_account.person_integration) =
  let tr ko en = Say.resolve lang (Say.make ~ko ~en) in
  let methods =
    match it.connect with
    | [] -> tr "연결 방법 없음" "no way to connect"
    | xs ->
        String.concat ","
          (List.map Wire_account.connect_method_to_string xs)
  in
  let calls_str =
    match it.calls with
    | Wire_account.Calls_allowed -> "OK"
    | Wire_account.Calls_refused r ->
        tr "거절됨: " "refused: " ^ Wire_account.integration_refusal_to_string r
  in
  let models_str =
    match it.models with
    | [] -> tr "부를 수 있는 모델 없음" "no model to call"
    | xs ->
        let names = List.map (fun (m : Wire_account.person_model) -> m.model) xs in
        let shown = 2 in
        if List.length names <= shown + 1 then String.concat ", " names
        else
          Printf.sprintf "%s (+%d)"
            (String.concat ", " (List.take shown names))
            (List.length names - shown)
  in
  Printf.sprintf "%s (%s) [%s] %s · %s" it.integration_id it.display_name
    methods calls_str models_str

let format_account_line ~lang ~(acct_store : Account_store.t)
    (acc : Wire_account.provider_account) =
  let kind_str =
    match acc.kind with
    | Wire_account.Provider_login -> "login"
    | Wire_account.Provider_key ks ->
        "key:" ^ Wire_account.provider_key_state_to_string ks
  in
  let warn_tags =
    match acc.blocked with
    | None -> ""
    | Some b -> " [" ^ Wire_account.provider_blocked_to_string b ^ "]"
  in
  let runtimes =
    Account_store.runtimes_for_account ~provider_account_id:acc.provider_account_id
      acct_store
  in
  let rt_str =
    match runtimes with
    | [] -> Say.resolve lang (Say.make ~ko:"검증한 모델 없음" ~en:"no checked model")
    | rs ->
        rs
        |> List.map (fun (r : Wire_account.provider_runtime) ->
               let name = Say.resolve lang (Account_store.runtime_name r) in
               match r.unread with
               | None -> name
               | Some reason ->
                   Printf.sprintf "%s (%s)" name
                     (Say.resolve lang (Account_store.unread_reason reason)))
        |> String.concat ", "
  in
  Printf.sprintf "%s  [%s · %s]%s  -> %s" acc.provider_account_id
    acc.integration_id kind_str warn_tags rt_str

let render grid ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t) =
  let desired_w = Int.max 76 (Int.min 116 (rect.w * 4 / 5)) in
  let w = Int.min (Int.max 0 (rect.w - 2)) desired_w in
  let h = Int.min (Int.max 0 (rect.h - 2)) (Int.max 22 (rect.h - 2)) in
  let modal_r = Rect.centered ~outer:rect ~w ~h in
  if Rect.is_empty modal_r then ()
  else
    let lang = model.lang in
    let session = model.auth_session in
    let editing = model.account.token_editor.active in
    let title = Say.resolve lang (Say.make ~ko:"계정 · 세션" ~en:"Account & Session") in
    let badge_text =
      Say.resolve lang (Rbac.session_badge ~compact:true session)
    in
    let badge_tone =
      if Rbac.requires_auth_gate session then Theme.Status_critical
      else if Rbac.can_admin session then Theme.Status_ok
      else if Rbac.is_authenticated session then Theme.Status_attention
      else Theme.Status_historical
    in
    let hotkey =
      if editing then
        Say.resolve lang
          (Say.make ~ko:"[Enter] 적용 · [Ctrl+U] 지우기 · [Esc] 취소"
             ~en:"[Enter] Apply · [Ctrl+U] Wipe · [Esc] Cancel")
      else if model.account.clear_token_armed then
        Say.resolve lang
          (Say.make ~ko:"[c] 토큰 해제 확정 · [Esc] 취소"
             ~en:"[c] Confirm clear · [Esc] Cancel")
      else
        Say.resolve lang
          (Say.make ~ko:"[t] 토큰 · [c] 해제 · [f] 파일/환경 · [r] 재확인 · [Esc] 닫기"
             ~en:"[t] Token · [c] Clear · [f] File/Env · [r] Recheck · [Esc] Close")
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          badge =
            Some
              {
                glyph =
                  (if Rbac.requires_auth_gate session then Some Glyph.Locked
                   else None);
                text = badge_text;
                tone = Some badge_tone;
              };
          hotkey = Some hotkey;
          focused = true;
          elevated = true;
        }
    in
    if Rect.is_empty inner then ()
    else
      let bg = Color.of_rgb theme.surface_2 in
      let pad_x = if inner.w >= 56 then 2 else 1 in
      let content_x = inner.x + pad_x in
      let content_w = Int.max 0 (inner.w - (2 * pad_x)) in
      let anchor_st = Typography.anchor ~bg theme in
      let primary_st = Typography.primary ~bg theme in
      let struct_st = Typography.structure ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let acc_st = Typography.accent ~bg ~bold:true theme in
      let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
      let warn_st = Typography.status ~bg ~bold:true theme Theme.Status_attention in
      let crit_st = Typography.status ~bg ~bold:true theme Theme.Status_critical in
      let footer_h = if inner.h >= 8 then 1 else 0 in
      let body_bottom = Rect.bottom inner - footer_h in
      let body_clip =
        Rect.make ~x:content_x ~y:inner.y ~w:content_w
          ~h:(Int.max 0 (body_bottom - inner.y))
      in
      let operator_lines =
        if editing || model.account.clear_token_armed then []
        else Operator_accounts.section_lines model
      in
      let operator_detail = operator_lines <> [] && Operator_accounts.detail_open model in
      let selected =
        Account_store.selected_row ~rows:(Operator_accounts.visible_rows model) model.account
      in
      let selected_own_rows =
        match selected with
        | Some (Account_store.Own_account _)
          when not editing && not model.account.clear_token_armed
               && Rbac.is_allowed session Rbac.Manage_own_provider -> 1
        | Some (Account_store.Own_account _ | Account_store.Operator_account _) | None -> 0
      in
      let main_bottom =
        if operator_detail then inner.y
        else
          let operator_budget = Int.max 0 (body_bottom - inner.y - selected_own_rows) in
          body_bottom - Int.min operator_budget (Int.min 3 (List.length operator_lines))
      in
      let y = ref inner.y in
      (* Reserve the selected personal row before drawing session details,
         capabilities, and integrations into the same viewport. *)
      let line_ok () = !y < main_bottom - selected_own_rows in
      let next_line () = y := !y + 1 in
      (* Section 1: Identity & Session *)
      if line_ok () then begin
        let mode_s = mode_label ~lang session in
        let principal_s = Rbac.principal_display session in
        let binding_s =
          let base =
            Rbac.binding_display_to_string (Rbac.binding_display_of_session session)
          in
          match Rbac.binding_id_of_session session with
          | Some id -> Printf.sprintf "%s (%s)" base id
          | None -> base
        in
        let role_s = Rbac.role_display session in
        let adv =
          put_kv grid ~clip:body_clip ~x:content_x ~y:!y ~key_st:struct_st
            ~val_st:anchor_st ~key:"Mode" mode_s
        in
        let sep_x = content_x + adv + 3 in
        ignore
          (put_kv grid ~clip:body_clip ~x:sep_x ~y:!y ~key_st:struct_st
             ~val_st:ok_st ~key:"Role" role_s);
        next_line ();
        if line_ok () then begin
          let adv_p =
            put_kv grid ~clip:body_clip ~x:content_x ~y:!y ~key_st:struct_st
              ~val_st:primary_st ~key:"Principal" principal_s
          in
          let bx = content_x + adv_p + 3 in
          ignore
            (put_kv grid ~clip:body_clip ~x:bx ~y:!y ~key_st:struct_st
               ~val_st:primary_st ~key:"Binding" binding_s);
          next_line ()
        end;
        if line_ok () then begin
          ignore
            (put_kv grid ~clip:body_clip ~x:content_x ~y:!y ~key_st:struct_st
               ~val_st:whisper_st ~key:"Token"
               (token_source_label ~lang model.account.token_source));
          next_line ()
        end;
        if model.account.clear_token_armed && line_ok () then begin
          let warn_txt =
            Say.resolve lang
              (Say.make
                 ~ko:"토큰 해제 확인: 한 번 더 [c]를 누르면 토큰 해제 · [Esc] 취소"
                 ~en:"Press [c] again to clear token, [Esc] to cancel")
          in
          ignore
            (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y ~style:warn_st
               warn_txt);
          next_line ()
        end
      end;
      (* Active auth error detail (scrubbed) *)
      (match Rbac.auth_error_detail_of_session session with
      | Some detail when line_ok () ->
          let clean =
            Chat_transcript.scrub_secrets_in_text detail
            |> Text_util.sanitize_single_line
          in
          ignore
            (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y ~style:crit_st
               (Glyph.to_utf8 Glyph.Locked ^ " Auth error: " ^ clean));
          next_line ()
      | Some _ | None -> ());
      (* Inline Masked Token / PAT Editor *)
      if editing && line_ok () then begin
        let strip_r = Rect.make ~x:content_x ~y:!y ~w:content_w ~h:1 in
        let edit_bg = Color.of_rgb theme.selection_bg in
        let edit_st = Typography.anchor ~bg:edit_bg theme in
        Cell_grid.fill_rect ~clip:body_clip grid ~rect:strip_r ~style:edit_st ();
        let masked = Account_store.masked_draft_display model.account.token_editor in
        let prompt =
          Say.resolve lang
            (Say.make ~ko:"Bearer / PAT 입력 (마스킹): "
               ~en:"Bearer / PAT (masked): ")
        in
        let adv =
          put_clipped grid ~clip:strip_r ~x:content_x ~y:!y ~style:edit_st
            (prompt ^ masked)
        in
        let cur_x = content_x + adv in
        if cur_x < Rect.right strip_r then
          Cell_grid.put_ascii ~clip:strip_r grid ~x:cur_x ~y:!y
            ~style:
              (Style.make ~fg:(Color.of_rgb theme.surface_2)
                 ~bg:(Color.of_rgb theme.accent) ())
            ' ';
        next_line ();
        (match model.account.token_editor.error with
        | Some err when line_ok () ->
            ignore
              (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y ~style:crit_st
                 err);
            next_line ()
        | Some _ | None -> ())
      end;
      (* Section 2: Multi-Account Own-Provider Management *)
      if line_ok () then begin
        let hdr =
          Say.resolve lang
            (Say.make ~ko:"내 모델 계정" ~en:"My model accounts")
        in
        Card.draw_hairline ~pad_x ~label:hdr ~focused:false ~bg grid ~rect:inner
          ~y:!y ~theme;
        next_line ()
      end;
      (match Rbac.decide session Rbac.Manage_own_provider with
      | Rbac.Denied reason ->
          if line_ok () then begin
            let msg = Say.resolve lang (Rbac.deny_reason_say reason) in
            ignore (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y ~style:whisper_st msg);
            next_line ()
          end
      | Rbac.Allowed ->
          (* Explicit HTTP 403 scope banner *)
          (match model.account.own_provider_forbidden with
          | Some detail when line_ok () ->
              let clean =
                Chat_transcript.scrub_secrets_in_text detail
                |> Text_util.sanitize_single_line
              in
              ignore
                (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                   ~style:crit_st
                   (Glyph.to_utf8 Glyph.Locked
                    ^ " HTTP 403 (read_state or manage_own_provider required): " ^ clean));
              next_line ()
          | Some _ | None -> ());
          (* Integrations scope honesty *)
          if line_ok () then begin
            match model.account.integrations with
            | Observed.Loading _ ->
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:whisper_st
                     (Say.resolve lang
                        (Say.make ~ko:"연결할 수 있는 서비스를 읽는 중..."
                           ~en:"Reading the services you can connect...")));
                next_line ()
            | Observed.Failed { reason; _ } ->
                let clean =
                  Chat_transcript.scrub_secrets_in_text reason
                  |> Text_util.sanitize_single_line
                in
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:warn_st
                     (Say.resolve lang
                        (Say.make ~ko:"연결할 수 있는 서비스를 읽지 못했습니다: "
                           ~en:"The services you can connect could not be read: ")
                      ^ clean));
                next_line ()
            | Observed.Unreported | Observed.Absent ->
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:whisper_st
                     (Say.resolve lang
                        (Say.make ~ko:"연결할 수 있는 서비스를 아직 읽지 않았습니다 ([r] 새로고침)"
                           ~en:"The services you can connect are not read yet ([r] refresh)")));
                next_line ()
            | Observed.Value { data; _ } ->
                if data.integrations = [] then begin
                  ignore
                    (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                       ~style:whisper_st
                       (Say.resolve lang
                          (Say.make ~ko:"이 서버에는 연결할 수 있는 서비스가 없습니다"
                             ~en:"This server has no service to connect")));
                  next_line ()
                end
                else
                  List.iter
                    (fun (it : Wire_account.person_integration) ->
                      if line_ok () then begin
                        let st =
                          match it.calls with
                          | Wire_account.Calls_allowed -> struct_st
                          | Wire_account.Calls_refused _ -> warn_st
                        in
                        ignore
                          (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                             ~style:st (format_integration_line ~lang it));
                        next_line ()
                      end)
                    data.integrations
          end;
          (* Active CLI login status if running *)
          (match Runtime_store.setup_login_receipt model.runtime with
          | Some r when line_ok () ->
              let extra =
                match model.runtime.setup_login_device_code with
                | Some code -> " · code=" ^ code
                | None -> (
                    match model.runtime.setup_login_auth_url with
                    | Some url -> " · " ^ url
                    | None -> "")
              in
              let line =
                Printf.sprintf "Active CLI login: %s [%s] (%s)%s"
                  r.integration_id r.status r.login_id extra
              in
              ignore
                (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                   ~style:acc_st line);
              next_line ()
          | Some _ | None -> ());
          (* Last verification result if present *)
          (match Account_store.last_verification model.account with
          | Some (acc_id, resp) when line_ok () ->
              let module Check = Wire_account.Verification in
              let clean text =
                Chat_transcript.scrub_secrets_in_text text |> Text_util.sanitize_single_line in
              let st, detail =
                match resp.outcome with
                | Check.Recorded record ->
                    ok_st, Printf.sprintf "%s (%s)"
                      (clean resp.runtime_id) (Check.recorded_name record)
                | Check.Refused { code; message } ->
                    warn_st, Printf.sprintf "%s · %s" (Check.code_name code) (clean message)
              in
              let mark ok lbl = (if ok then "✓" else "✗") ^ lbl in
              let checks =
                String.concat " "
                  [
                    mark resp.response
                      (Say.resolve lang (Say.make ~ko:"응답" ~en:"resp"));
                    mark resp.tool_called
                      (Say.resolve lang (Say.make ~ko:"도구" ~en:"tool"));
                    mark resp.tool_roundtrip
                      (Say.resolve lang (Say.make ~ko:"왕복" ~en:"rt"));
                  ]
              in
              let model_id =
                match resp.observed_model with
                | Some observed when not (String.equal observed resp.selected_model) ->
                    clean resp.selected_model ^ " → " ^ clean observed
                | None | Some _ -> clean resp.selected_model
              in
              let line =
                Printf.sprintf "%s · %s · %s [%s] · %s · %s"
                  (Say.resolve lang (Say.make ~ko:"최근 검증" ~en:"Last check"))
                  (clean acc_id) (Check.status_name resp) checks model_id detail
              in
              ignore
                (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y ~style:st
                   line);
              next_line ()
          | Some _ | None -> ());
          (* Provider accounts list, including any row reserved above. *)
          let line_ok () = !y < main_bottom in
          if line_ok () then begin
            match model.account.provider_accounts with
            | Observed.Loading _ ->
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:whisper_st
                     (Say.resolve lang
                        (Say.make ~ko:"내 계정을 읽는 중..." ~en:"Reading your accounts...")));
                next_line ()
            | Observed.Failed { reason; _ } ->
                let clean =
                  Chat_transcript.scrub_secrets_in_text reason
                  |> Text_util.sanitize_single_line
                in
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:warn_st
                     (Say.resolve lang
                        (Say.make ~ko:"내 계정을 읽지 못했습니다: "
                           ~en:"Your accounts could not be read: ")
                      ^ clean));
                next_line ()
            | Observed.Unreported | Observed.Absent ->
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:whisper_st
                     (Say.resolve lang
                        (Say.make ~ko:"내 계정을 아직 읽지 않았습니다 ([r] 새로고침)"
                           ~en:"Your accounts are not read yet ([r] refresh)")));
                next_line ()
            | Observed.Value { data; _ } ->
                if data.provider_accounts = [] then begin
                  ignore
                    (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                       ~style:whisper_st
                       (Say.resolve lang
                          (Say.make ~ko:"연결한 계정이 없습니다 ([l] 로그인 · [K] API 키 등록)"
                             ~en:"No account is connected ([l] sign in · [K] add an API key)")));
                  next_line ()
                end
                else
                  let is_selected (acc : Wire_account.provider_account) =
                    match selected with
                    | Some row ->
                        Account_store.equal_account_row row
                          (Account_store.Own_account acc.provider_account_id)
                    | None -> false
                  in
                  let selected_index = List.find_index is_selected data.provider_accounts in
                  let first = Int.max 0 (Option.value selected_index ~default:0 - (main_bottom - !y) + 1) in
                  List.iter
                    (fun (acc : Wire_account.provider_account) ->
                      if line_ok () then begin
                        let is_sel = is_selected acc in
                        let rbg =
                          Color.of_rgb
                            (if is_sel then theme.selection_bg else theme.surface_2)
                        in
                        let row_r =
                          Rect.make ~x:content_x ~y:!y ~w:content_w ~h:1
                        in
                        Cell_grid.fill_rect ~clip:body_clip grid ~rect:row_r
                          ~style:(Typography.primary ~bg:rbg theme) ();
                        let prefix =
                          if is_sel then Glyph.to_utf8 Glyph.Left_rail ^ " "
                          else "  "
                        in
                        let st =
                          if is_sel then Typography.anchor ~bg:rbg theme
                          else Typography.primary ~bg:rbg theme
                        in
                        let txt =
                          prefix
                          ^ format_account_line ~lang ~acct_store:model.account acc
                        in
                        ignore
                          (put_clipped grid ~clip:row_r ~x:content_x ~y:!y
                             ~style:st txt);
                        next_line ()
                      end)
                    (List.drop first data.provider_accounts)
          end);
      (* Section 4: Operator accounts, admin only (RFC
         operator-quota-under-accounts §4.3) *)
      List.iter
        (fun (line : Operator_accounts.line) ->
          if !y < body_bottom then begin
            (match line.tone with
            | Operator_accounts.Tone_header ->
                Card.draw_hairline ~pad_x ~label:line.text ~focused:false ~bg
                  grid ~rect:inner ~y:!y ~theme
            | Operator_accounts.Tone_selected_row ->
                let sel_bg = Color.of_rgb theme.selection_bg in
                let row_r = Rect.make ~x:content_x ~y:!y ~w:content_w ~h:1 in
                Cell_grid.fill_rect ~clip:body_clip grid ~rect:row_r
                  ~style:(Typography.primary ~bg:sel_bg theme) ();
                ignore
                  (put_clipped grid ~clip:row_r ~x:content_x ~y:!y
                     ~style:(Typography.anchor ~bg:sel_bg theme)
                     (Glyph.to_utf8 Glyph.Left_rail ^ " " ^ line.text))
            | Operator_accounts.Tone_row ->
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:primary_st ("  " ^ line.text))
            | Operator_accounts.Tone_detail ->
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:struct_st ("  " ^ line.text))
            | Operator_accounts.Tone_muted ->
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:whisper_st line.text)
            | Operator_accounts.Tone_warning ->
                ignore
                  (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y
                     ~style:warn_st ("  " ^ line.text)));
            next_line ()
          end)
        (let op_rem = Int.max 0 (body_bottom - !y) in
         let op_h =
           if (not operator_detail) && op_rem >= 2 then op_rem - 1 else op_rem
         in
         Operator_accounts.viewport_lines ~height:op_h model operator_lines);
      (* Collapsed capability summary below accounts *)
      if !y < body_bottom then begin
        let cap_rows = Rbac.capability_rows_of_session session in
        let allowed_n, denied_items =
          List.fold_left
            (fun (ok_n, denied) (row : Rbac.capability_row) ->
              match row.verdict with
              | Rbac.Allowed -> (ok_n + 1, denied)
              | Rbac.Denied reason ->
                  let item =
                    Printf.sprintf "%s (%s)" row.key
                      (Say.resolve lang (Rbac.short_deny_reason_say reason))
                  in
                  (ok_n, item :: denied))
            (0, []) cap_rows
        in
        let denied_n = List.length denied_items in
        let summary =
          if denied_n = 0 then
            Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "권한: 전체 허용 (%d/%d)" allowed_n (allowed_n + denied_n))
                 ~en:(Printf.sprintf "Capabilities: all allowed (%d/%d)" allowed_n (allowed_n + denied_n)))
          else
            let preview = String.concat ", " (List.rev denied_items) in
            Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "권한: 허용 %d · 제한 %d (%s)" allowed_n denied_n preview)
                 ~en:(Printf.sprintf "Capabilities: %d allowed · %d restricted (%s)" allowed_n denied_n preview))
        in
        let st = if denied_n = 0 then ok_st else whisper_st in
        ignore (put_clipped grid ~clip:body_clip ~x:content_x ~y:!y ~style:st summary);
        next_line ()
      end;
      (* Bottom truthful action bar *)
      if footer_h > 0 then begin
        let fy = Rect.bottom inner - 1 in
        let f_clip = Rect.make ~x:content_x ~y:fy ~w:content_w ~h:1 in
        let bar =
          if editing then
            Say.resolve lang
              (Say.make
                 ~ko:"[Enter] 토큰 적용  ·  [Ctrl+U] 지우기  ·  [Esc] 입력 취소 (붙여넣기 지원)"
                 ~en:"[Enter] Apply token  ·  [Ctrl+U] Wipe  ·  [Esc] Cancel (paste supported)")
          else if model.account.clear_token_armed then
            Say.resolve lang
              (Say.make
                 ~ko:"토큰 해제 대기 중: [c] 다시 눌러 확정  ·  [Esc] 취소"
                 ~en:"Clear token armed: press [c] again to confirm  ·  [Esc] cancel")
          else if Rbac.is_allowed session Rbac.Manage_own_provider then
            let login_extra =
              if Option.is_some (Runtime_store.active_setup_login_id model.runtime)
              then " · [e] Input · [L] Poll · [x] Cancel"
              else ""
            in
            let keeper_extra =
              if Rbac.is_allowed session Rbac.Manage_own_keeper then
                Say.resolve lang
                  (Say.make ~ko:" · [p] 개인 키퍼" ~en:" · [p] Keepers")
              else ""
            in
            Say.resolve lang
              (Say.make
                 ~ko:
                   ("[t] 토큰 · [c] 해제 · [f] 파일/환경 · [l] 로그인 · [K] 키 추가 · [u] 키 교체 · [d] 키 삭제 · [v] 검증 · [r] 새로고침"
                   ^ keeper_extra ^ login_extra)
                 ~en:
                   ("[t] Token · [c] Clear · [f] File/Env · [l] Login · [K] Add Key · [u] Rotate Key · [d] Remove Key · [v] Verify · [r] Refresh"
                   ^ keeper_extra ^ login_extra))
          else
            Say.resolve lang
              (Say.make
                 ~ko:"[t] 토큰 설정/교체  ·  [c] 토큰 해제  ·  [f] 파일/환경  ·  [r] 세션 재확인  ·  [?] 도움말  ·  [Esc] 닫기"
                 ~en:"[t] Set/Rotate Token  ·  [c] Clear Token  ·  [f] File/Env  ·  [r] Recheck Session  ·  [?] Help  ·  [Esc] Close")
        in
        let bar =
          match Operator_accounts.footer_hint model with
          | Some hint when operator_lines <> [] ->
              let hint = Say.resolve lang hint in
              if operator_detail then hint else hint ^ " · " ^ bar
          | Some _ | None -> bar
        in
        ignore (put_clipped grid ~clip:f_clip ~x:content_x ~y:fy ~style:acc_st bar)
      end
