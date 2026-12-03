open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

(* The item slot determines the little print signed by the shopkeeper. *)
let signature (slot : Keeper_portrait_item.slot) =
  match slot with
  | Head -> "(o_o)^", Say.make ~ko:"빈 정수리를 쓸어 본다." ~en:"Pats the bare crown of his skull."
  | Face -> "(O_-)o", Say.make ~ko:"눈구멍에 손가락으로 동그라미를 그린다." ~en:"Frames one squinting eye socket."
  | Neck -> "(o_o)><", Say.make ~ko:"휑한 옷깃을 여민다." ~en:"Clutches his collar."
  | Hand -> "(o_o)\\_", Say.make ~ko:"빈 손바닥을 물끄러미 본다." ~en:"Studies his empty palm."
  | Back -> "<(o_o)", Say.make ~ko:"슬그머니 어깨 너머를 본다." ~en:"Peers over his shoulder."
  | Base -> "(v_v)", Say.make ~ko:"발치의 빈 자리를 내려다본다." ~en:"Looks down at the empty plinth."

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ~lang (book : Work_store.receipt_book) =
  if Rect.is_empty rect then 0
  else
    let bg = Color.of_rgb theme.surface_1 in
    let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
    let y = ref rect.y in
    let line style text =
      if !y < Rect.bottom rect then begin
        ignore (Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:!y ~max_w:rect.w ~style text);
        incr y
      end
    in
    let title = say ~ko:"상점 주인의 영수증   % 닫기" ~en:"Shopkeeper's receipts   % close" in
    let label =
      match book.receipts with
      | Observed.Value { reading = Read_failed _; _ } ->
          say ~ko:"갱신 실패 · 마지막 조회" ~en:"Refresh failed · last read" ^ " · " ^ title
      | Observed.Value { reading = (Idle | Reading _); freshness = Stale; _ } ->
          say ~ko:"마지막 조회" ~en:"Last read" ^ " · " ^ title
      | Observed.Value { reading = (Idle | Reading _); freshness = Fresh; _ }
      | Loading _ | Absent | Unreported | Failed _ ->
          title
    in
    Card.draw_hairline ~pad_x:0 ~bg ~label grid ~rect ~y:!y ~theme;
    incr y;
    (match book.receipts with
     | Observed.Value { data = []; reading = Read_failed failure; _ } ->
         line (Typography.whisper ~bg theme) failure.reason
     | Observed.Value { data = []; reading = Reading _; _ }
     | Observed.Value { data = []; reading = Idle; freshness = Stale; _ } -> ()
     | Observed.Value { data = []; reading = Idle; freshness = Fresh; _ } ->
         line (Typography.whisper ~bg theme)
           (say ~ko:"☠  아직 구매한 아이템이 없습니다." ~en:"☠  No items purchased yet.")
     | Observed.Value { data; _ } ->
         (match Work_store.selected_receipt book with
          | None ->
              line (Typography.whisper ~bg theme)
                (say ~ko:"고른 영수증이 없습니다. < > 로 이동하세요." ~en:"Receipt no longer listed. Browse with < >.")
          | Some r ->
              line (Typography.primary ~bg theme)
                (Printf.sprintf "#%d  %s  ·  %s" r.seq (Keeper_portrait_item.id r.item) (Format_val.format_milli_candles r.amount_milli));
              let face, gesture = signature (Keeper_portrait_item.slot r.item) in
              line (Typography.accent ~bg theme) (face ^ "  " ^ Say.resolve lang gesture);
              line (Typography.whisper ~bg theme) r.at;
              if List.length data > 1 || Option.is_some book.next_before_seq then line (Typography.whisper ~bg theme)
                (say ~ko:"< 이전 영수증   > 최근 영수증" ~en:"< older receipt   > newer receipt"))
     | (Observed.Loading _ | Absent | Unreported | Failed _) as obs ->
         let remaining = { rect with y = !y; h = Int.min 2 (Rect.bottom rect - !y) } in
         Ops_common.draw_observed_empty grid ~rect:remaining ~theme ~lang obs
           ~empty_msg:(Say.make ~ko:"영수증 없음" ~en:"No receipts");
         y := !y + remaining.h);
    !y - rect.y
