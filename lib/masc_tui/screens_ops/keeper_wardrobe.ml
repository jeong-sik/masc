open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_term
open Masc_tui_ui

module Item = Keeper_portrait_item
module Draw = Keeper_portrait_draw
module Art = Keeper_portrait_style
module Scene = Keeper_portrait_scene

(* Downsampling the full thumbnail lets its flame and ink highlights share a
   terminal cell. Resize and balance refresh reuse the same styled outfit. *)
let last_portrait = Domain.DLS.new_key (fun () -> None)
let image ~name ~style equipment =
  let key = name, style, equipment in
  match Domain.DLS.get last_portrait with
  | Some (held, pixels) when held = key -> pixels
  | Some _ | None ->
      let body = Keeper_portrait_look.body_of_name name in
      let size = match Draw.size_of_int 48 with
        | Some size -> size
        | None -> invalid_arg "Keeper wardrobe thumbnail outside portrait size range" in
      let portrait = Draw.render ~style body equipment size in
      let pixels : Png_decode.rgba_image =
        { width = portrait.edge; height = portrait.edge; rgba = Bytes.of_string portrait.rgba } in
      Domain.DLS.set last_portrait (Some (key, pixels));
      pixels

let draw ~name ~(theme : Theme.t) ~lang ~preview ~portrait_style ~scene ~memory_scene ~freshness ~request_available grid ~(rect : Rect.t) account_read =
  if Rect.is_empty rect then 0 else begin
    let bg = Color.of_rgb theme.surface_1 in
    let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
    let y = ref rect.y in
    let line style s =
      if !y < Rect.bottom rect then begin
        ignore (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:!y ~style
          (Text_util.sanitize_single_line s));
        incr y
      end
    in
    let style = match portrait_style with Some style -> style | None -> Art.of_name name in
    let style_name = match style with
      | Art.Classic -> say ~ko:"클래식" ~en:"Classic"
      | Art.Gothic -> say ~ko:"고딕" ~en:"Gothic"
      | Art.Gore -> say ~ko:"고어" ~en:"Gore"
    in
    let style_hint = "S " ^ (match portrait_style with
      | Some _ -> style_name
      | None -> (say ~ko:"자동" ~en:"Auto") ^ " (" ^ style_name ^ ")")
    in
    let scene_hint = "w " ^ (match scene with
      | None -> say ~ko:"초상화" ~en:"Portrait"
      | Some Scene.Chapel -> say ~ko:"예배당" ~en:"Chapel"
      | Some Scene.Eclipse -> say ~ko:"일식" ~en:"Eclipse")
    in
    let picture_controls = scene_hint ^ "  " ^ style_hint in
    let draw_portrait ~reserve equipment =
      let h = Rect.bottom rect - !y - reserve in
      if h > 1 then begin
        Halfblock.draw_rgba grid ~bg_rgb:theme.surface_1 ~rect:{ rect with y = !y; h }
          (image ~name ~style equipment);
        y := !y + h
      end
    in
    let normal = Typography.primary ~bg theme in
    let muted = Typography.whisper ~bg theme in
    let window_hint = say ~ko:"   * 선물 창문 ↗" ~en:"   * Gift windows ↗" in
    let draw_closed_shop label portrait =
      line muted label;
      match portrait with
      | Keeper_portrait_equipment.Ready equipment ->
          draw_portrait ~reserve:1 equipment;
          line muted (picture_controls ^ window_hint)
      | Keeper_portrait_equipment.Unavailable reason -> line normal reason
    in
    Card.draw_hairline ~pad_x:0 ~bg ~label:(say ~ko:"캔들 · 옷장   ☠  % 영수증" ~en:"Candle wardrobe   ☠  % Receipts")
      grid ~rect ~y:!y ~theme;
    incr y;
    (match scene with
     | Some _ ->
         let open Masc_tui_store.Work_store in
         line normal scene_hint;
         (match memory_scene with
          | Some (Painted_scene (_, pixels) | Revalidating_scene (_, pixels)) ->
              let h = Rect.bottom rect - !y - 1 in
              if h > 1 then begin
                Halfblock.draw_rgba grid ~bg_rgb:theme.surface_1 ~rect:{rect with y = !y; h} pixels;
                y := !y + h
              end
          | Some (Loading_scene (Drawing _)) | Some (Other_painter _) ->
              line muted (say ~ko:"현재 기억으로 그리는 중…" ~en:"Painting the current memories…")
          | Some Empty_scene -> line muted (say ~ko:"아직 그릴 기억이 없습니다." ~en:"No memories to paint yet.")
          | Some Uncertain_scene -> line muted (say ~ko:"그림 생성 결과 미확인" ~en:"Painting outcome unconfirmed")
          | Some (Scene_error reason) -> line muted (Say.resolve lang reason)
          | Some (Loading_scene (Checking | Rechecking _ | Fetching_image _)) | None ->
              line muted (say ~ko:"기억 풍경 불러오는 중…" ~en:"Loading the memory scene…"));
         line muted (say ~ko:"w 다음 장면   S·<> 옷장" ~en:"w Next scene   S/<> Wardrobe")
     | None ->
      match account_read with
        | Wire_wardrobe.Off portrait ->
            draw_closed_shop (say ~ko:"Candle 꺼짐" ~en:"Candle is off") portrait
        | Wire_wardrobe.Disabled (reason, portrait) ->
            draw_closed_shop reason portrait
        | Wire_wardrobe.Ready account ->
            let preview = List.find_opt
              (fun (entry : Wire_wardrobe.entry) -> Some entry.item = preview)
              account.catalog in
            let summary = Format_val.format_milli_candles account.balance_milli in
            let owned = Printf.sprintf "%s %d" (say ~ko:"보유" ~en:"Owned") (List.length account.owned) in
            let stale = match freshness with
              | Observed.Fresh -> ""
              | Observed.Stale -> say ~ko:" · 이전 조회" ~en:" · last read" in
            line normal (String.concat " · " [summary; owned] ^ stale);
            let equipment = match preview with
              | None ->
                  line normal (say ~ko:"현재 착용" ~en:"Current outfit");
                  account.equipment
              | Some entry ->
                  let slot = Item.slot entry.item in
                  line normal (Printf.sprintf "%s · %s" (Item.id entry.item) (Item.slot_id slot));
                  let price = match entry.price_milli with
                    | None -> say ~ko:"가격 미설정" ~en:"Unpriced"
                    | Some p -> Format_val.format_milli_candles p in
                  let state =
                    if List.mem entry.item account.owned then say ~ko:"보유" ~en:"Owned"
                    else match entry.price_milli with
                    | Some p when p > account.balance_milli ->
                        Format_val.format_milli_candles (p - account.balance_milli)
                        ^ say ~ko:" 부족" ~en:" short"
                    | Some _ -> say ~ko:"구매 가능" ~en:"Affordable"
                    | None -> "" in
                  let worn = if Item.in_slot account.equipment slot = Some entry.item
                    then [say ~ko:"착용 중" ~en:"Worn"] else [] in
                  line muted (String.concat " · " (List.filter ((<>) "") (price :: state :: worn)));
                  Item.preview entry.item account.equipment
            in
            if request_available then line normal (say ~ko:"R  요청 초안 작성" ~en:"R  Draft request in Chat");
            draw_portrait ~reserve:1 equipment;
            line muted (picture_controls ^ say ~ko:"  <> 장신구" ~en:"  <> Items" ^ window_hint));
    !y - rect.y
  end
