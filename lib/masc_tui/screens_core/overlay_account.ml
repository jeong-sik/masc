open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store
module Sheet = Account_sheet

type pen = {
  grid : Cell_grid.t;
  theme : Theme.t;
  inner : Rect.t;  (** Inside the border of the card. *)
  pad_x : int;
}

let bg (theme : Theme.t) = Color.of_rgb theme.surface_2

let style { theme; _ } tone =
  let bg = bg theme in
  match tone with
  | Sheet.Strong -> Typography.anchor ~bg theme
  | Sheet.Body -> Typography.primary ~bg theme
  | Sheet.Label -> Typography.structure ~bg theme
  | Sheet.Quiet -> Typography.whisper ~bg theme
  | Sheet.Accent -> Typography.accent ~bg ~bold:true theme
  | Sheet.Status status -> Typography.status ~bg ~bold:true theme status

(* The one row at [y] that text can take. *)
let line { inner; pad_x; _ } y =
  Rect.make ~x:(inner.x + pad_x) ~y ~w:(Int.max 0 (inner.w - (2 * pad_x))) ~h:1

(* The column after the text. *)
let put { grid; _ } ~(line : Rect.t) ~x ~style text =
  let max_width = Rect.right line - x in
  if max_width <= 0 then x
  else
    x
    + Cell_grid.put_text ~clip:line grid ~x ~y:line.y ~style
        (Grapheme.truncate_to_width ~max_width text)

(* {1 Rows} *)

let gap_between_fields = 3

let draw_fields pen ~(line : Rect.t) fields =
  let draw x (field : Sheet.field) =
    let x = put pen ~line ~x ~style:(style pen Sheet.Label) (field.name ^ ": ") in
    put pen ~line ~x ~style:(style pen field.tone) field.value + gap_between_fields
  in
  ignore (List.fold_left draw line.x fields : int)

let fill { grid; _ } ~line ~style = Cell_grid.fill_rect ~clip:line grid ~rect:line ~style ()

let draw_token_editor ({ grid; theme; _ } as pen) ~(line : Rect.t) text =
  let style = Typography.anchor ~bg:(Color.of_rgb theme.selection_bg) theme in
  fill pen ~line ~style;
  let x = put pen ~line ~x:line.x ~style text in
  let cursor =
    Style.make ~fg:(Color.of_rgb theme.surface_2) ~bg:(Color.of_rgb theme.accent) ()
  in
  Cell_grid.put_ascii ~clip:line grid ~x ~y:line.y ~style:cursor ' '

let draw_account ({ theme; _ } as pen) ~(line : Rect.t) ~selected text =
  if selected then begin
    let style = Typography.anchor ~bg:(Color.of_rgb theme.selection_bg) theme in
    fill pen ~line ~style;
    ignore (put pen ~line ~x:line.x ~style (Glyph.to_utf8 Glyph.Left_rail ^ " " ^ text) : int)
  end
  else ignore (put pen ~line ~x:line.x ~style:(style pen Sheet.Body) ("  " ^ text) : int)

let draw_row ({ grid; theme; inner; pad_x } as pen) y row =
  let line = line pen y in
  match row with
  | Sheet.Text (tone, text) ->
      ignore (put pen ~line ~x:line.x ~style:(style pen tone) text : int)
  | Sheet.Fields fields -> draw_fields pen ~line fields
  | Sheet.Section label ->
      Card.draw_hairline ~pad_x ~label ~focused:false ~bg:(bg theme) grid ~rect:inner ~y ~theme
  | Sheet.Token_editor text -> draw_token_editor pen ~line text
  | Sheet.Account { selected; text } -> draw_account pen ~line ~selected text

(* The rows that a body [height] rows tall shows. The head does not scroll, but
   leaves a row for the account that keys act on. *)
let in_view ~height (sheet : Sheet.t) =
  let left_for_account = if Option.is_some sheet.cursor then 1 else 0 in
  let head = List.take (Int.max 0 (height - left_for_account)) sheet.head in
  let room = Int.max 0 (height - List.length head) in
  let start =
    match sheet.cursor with
    | Some { first; last } -> Int.max 0 (Int.min first (last - room + 1))
    | None -> 0
  in
  head @ List.take room (List.drop start sheet.list)

(* {1 The card} *)

let badge lang session : Card.badge =
  let locked = Rbac.requires_auth_gate session in
  {
    glyph = (if locked then Some Glyph.Locked else None);
    text = Say.resolve lang (Rbac.session_badge ~compact:true session);
    tone =
      Some
        (if locked then Theme.Status_critical
         else if Rbac.can_admin session then Theme.Status_ok
         else if Rbac.is_authenticated session then Theme.Status_attention
         else Theme.Status_historical);
  }

let hotkey : Sheet.input -> Say.t = function
  | Typing_token ->
      Say.make ~ko:"[Enter] 적용 · [Ctrl+U] 지우기 · [Esc] 취소"
        ~en:"[Enter] Apply · [Ctrl+U] Wipe · [Esc] Cancel"
  | Confirming_clear ->
      Say.make ~ko:"[c] 토큰 해제 확정 · [Esc] 취소" ~en:"[c] Confirm clear · [Esc] Cancel"
  | Choosing_account ->
      Say.make ~ko:"[t] 토큰 · [c] 해제 · [f] 파일/환경 · [r] 재확인 · [Esc] 닫기"
        ~en:"[t] Token · [c] Clear · [f] File/Env · [r] Recheck · [Esc] Close"

(* {1 The keys at the bottom} *)

let login_keys (runtime : Runtime_state.t) =
  match Runtime_accounts_store.active_setup_login_id runtime with
  | None -> []
  | Some login_id ->
      let page =
        if not runtime.setup_login_stream_lost && Option.is_some runtime.setup_login_auth_url then
          [ Say.make ~ko:"[o] 페이지" ~en:"[o] Page" ]
        else []
      in
      let input =
        if Runtime_accounts_store.may_send_setup_login_input ~login_id runtime then
          [ Say.make ~ko:"[e] 입력" ~en:"[e] Input" ]
        else []
      in
      let cancel =
        if runtime.setup_login_cancelling then []
        else [ Say.make ~ko:"[x] 취소" ~en:"[x] Cancel" ]
      in
      page @ input @ [ Say.make ~ko:"[L] 상태 확인" ~en:"[L] Poll" ] @ cancel

let own_provider_keys (model : Model.t) =
  let keepers =
    if Rbac.is_allowed model.auth_session Rbac.Manage_own_keeper then
      [ Say.make ~ko:"[p] 개인 Keeper" ~en:"[p] Keepers" ]
    else []
  in
  [
    Say.make ~ko:"[t] 토큰" ~en:"[t] Token";
    Say.make ~ko:"[c] 해제" ~en:"[c] Clear";
    Say.make ~ko:"[f] 파일/환경" ~en:"[f] File/Env";
    Say.make ~ko:"[l] 로그인" ~en:"[l] Login";
    Say.make ~ko:"[K] 키 추가" ~en:"[K] Add Key";
    Say.make ~ko:"[u] 키 교체" ~en:"[u] Rotate Key";
    Say.make ~ko:"[d] 키 삭제" ~en:"[d] Remove Key";
    Say.make ~ko:"[v] 검증" ~en:"[v] Verify";
    Say.make ~ko:"[r] 새로고침" ~en:"[r] Refresh";
  ]
  @ keepers @ login_keys model.runtime

let session_keys =
  [
    Say.make ~ko:"[t] 토큰 설정/교체" ~en:"[t] Set/Rotate Token";
    Say.make ~ko:"[c] 토큰 해제" ~en:"[c] Clear Token";
    Say.make ~ko:"[f] 파일/환경" ~en:"[f] File/Env";
    Say.make ~ko:"[r] 세션 재확인" ~en:"[r] Recheck Session";
    Say.make ~ko:"[?] 도움말" ~en:"[?] Help";
    Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close";
  ]

let action_bar (model : Model.t) =
  let keys =
    match Sheet.input model.account with
    | Typing_token ->
        [
          Say.make ~ko:"[Enter] 토큰 적용" ~en:"[Enter] Apply token";
          Say.make ~ko:"[Ctrl+U] 지우기" ~en:"[Ctrl+U] Wipe";
          Say.make ~ko:"[Esc] 입력 취소 (붙여넣기 지원)" ~en:"[Esc] Cancel (paste supported)";
        ]
    | Confirming_clear ->
        [
          Say.make ~ko:"토큰 해제 대기 중: [c] 다시 눌러 확정"
            ~en:"Clear token armed: press [c] again to confirm";
          Say.make ~ko:"[Esc] 취소" ~en:"[Esc] cancel";
        ]
    | Choosing_account ->
        if Rbac.is_allowed model.auth_session Rbac.Manage_own_provider then
          own_provider_keys model
        else session_keys
  in
  String.concat " · " (List.map (Say.resolve model.lang) keys)

(* {1 The window} *)

(* A shorter card keeps every row for the sheet. *)
let least_height_with_action_bar = 8

let draw_inside pen (model : Model.t) =
  let has_bar = pen.inner.h >= least_height_with_action_bar in
  let height = if has_bar then pen.inner.h - 1 else pen.inner.h in
  Sheet.of_model model |> in_view ~height
  |> List.iteri (fun index row -> draw_row pen (pen.inner.y + index) row);
  if has_bar then
    draw_row pen (Rect.bottom pen.inner - 1) (Sheet.Text (Accent, action_bar model))

let render grid ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t) =
  let w = Int.min (Int.max 0 (rect.w - 2)) (Int.max 76 (Int.min 116 (rect.w * 4 / 5))) in
  let h = Int.max 0 (rect.h - 2) in
  let card = Rect.centered ~outer:rect ~w ~h in
  if not (Rect.is_empty card) then begin
    let title = Say.resolve model.lang (Say.make ~ko:"계정 · 세션" ~en:"Account & Session") in
    let inner =
      Card.draw ~cache grid ~rect:card ~theme
        {
          (Card.default_spec ~title) with
          badge = Some (badge model.lang model.auth_session);
          hotkey = Some (Say.resolve model.lang (hotkey (Sheet.input model.account)));
          focused = true;
          elevated = true;
        }
    in
    if not (Rect.is_empty inner) then
      draw_inside { grid; theme; inner; pad_x = (if inner.w >= 56 then 2 else 1) } model
  end
