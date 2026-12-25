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

(* Paint the light into the visible half-block samples so the model's raster
   stays intact for downloads, other frames and reduced-motion displays. *)
let light_scene room ~time ~moment grid (rect : Rect.t) (pixels : Png_decode.rgba_image) =
  let cols, rows = Halfblock.fit_cells ~image_pixels:(pixels.width, pixels.height)
      ~columns:rect.w ~rows:rect.h in
  let left = rect.x + (rect.w - cols) / 2 and top = rect.y + (rect.h - rows) / 2 in
  let seed = float_of_int (moment mod 1000) /. 1000. *. 2. *. Float.pi in
  let wave period = (Float.rem time period /. period) *. 2. *. Float.pi +. seed in
  let candle = 0.5 +. 0.33 *. sin (wave 4.7) +. 0.17 *. sin (wave 2.9) in
  let drift = sin (wave 17.) and corona = 0.62 +. 0.23 *. sin (wave 11.) in
  let shade x y color =
    match color with
    | Color.Default | Ansi16 _ | Ansi256 _ -> color
    | Rgb rgb ->
        let level, red, green, blue = match room with
          | Scene.Chapel ->
              let dx = x -. (0.5 +. 0.28 *. drift) and dy = y -. 0.80 in
              let pool = Float.max 0. (1. -. 2.8 *. dx *. dx -. 1.65 *. dy *. dy) in
              pool *. candle, 25., 12., 3.
          | Eclipse ->
              let distance = x +. 0.43 *. y -. (0.72 +. 0.42 *. drift) in
              let veil = Float.max 0. (1. -. 3.8 *. distance *. distance) in
              veil *. corona, -12., 5., 22. in
        let mix value change =
          let available = if change < 0. then value else 255 - value in
          value + int_of_float (Float.round (change *. level *. float_of_int available /. 255.)) in
        Color.rgb ~r:(mix (Color.red rgb) red) ~g:(mix (Color.green rgb) green)
          ~b:(mix (Color.blue rgb) blue)
  in
  for row = max 0 top to min (Cell_grid.rows grid - 1) (top + rows - 1) do
    let y = float_of_int (row - top) /. float_of_int rows in
    for col = max 0 left to min (Cell_grid.cols grid - 1) (left + cols - 1) do
      let x = (float_of_int (col - left) +. 0.5) /. float_of_int cols in
      let cell = Cell_grid.get grid ~x:col ~y:row in
      let half = 0.5 /. float_of_int rows in
      let style = {cell.style with fg = shade x y cell.style.fg; bg = shade x (y +. half) cell.style.bg} in
      Cell_grid.set_cell grid ~x:col ~y:row {cell with style}
    done
  done

let draw ~time ~name ~(theme : Theme.t) ~lang ~preview ~portrait_style ~scene ~memory_scene ~freshness ~request_available grid ~(rect : Rect.t) account_read =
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
    Card.draw_hairline ~pad_x:0 ~bg ~label:(say ~ko:"Candle · 옷장   ☠  % 영수증" ~en:"Candle wardrobe   ☠  % Receipts")
      grid ~rect ~y:!y ~theme;
    incr y;
    (match scene with
     | Some room ->
         let open Masc_tui_store.Work_store in
         let caption = match memory_scene with
           | Some {shown = Some _; phase = Loading_scene (Drawing _) | Other_painter _; _} ->
               scene_hint ^ say ~ko:" · 다음 순간 그리는 중…" ~en:" · Painting the next moment…"
           | Some {shown = Some _; phase = Retryable_scene; _} ->
               scene_hint ^ say ~ko:" · r 다시 그리기" ~en:" · r Retry painting"
           | Some {shown = Some _; phase = Uncertain_scene; _} ->
               scene_hint ^ say ~ko:" · 새 그림 확인 중" ~en:" · New painting unconfirmed"
           | Some {shown = None; _}
           | Some {phase = Loading_scene (Checking | Rechecking _ | Fetching_image _)
                          | Painted_scene | Empty_scene | Scene_error _; _}
           | None -> scene_hint in
         line normal caption;
         (match memory_scene with
          | Some {shown = Some frame; _} ->
              let h = Rect.bottom rect - !y - 1 in
              if h > 1 then begin
                let area = {rect with y = !y; h} in
                Halfblock.draw_rgba grid ~bg_rgb:theme.surface_1 ~rect:area frame.pixels;
                Option.iter (fun time -> light_scene room ~time ~moment:frame.edition.moment_ms
                  grid area frame.pixels) time;
                y := !y + h
              end
          | Some {phase = Loading_scene (Drawing _) | Other_painter _; _} ->
              line muted (say ~ko:"현재 기억으로 그리는 중…" ~en:"Painting the current memories…")
          | Some {phase = Empty_scene; _} ->
              line muted (say ~ko:"아직 그릴 기억이 없습니다." ~en:"No memories to paint yet.")
          | Some {phase = Retryable_scene; _} ->
              line muted (say ~ko:"그림이 아직 없습니다. r 다시 그리기" ~en:"No painting yet. Press r to retry.")
          | Some {phase = Uncertain_scene; _} ->
              line muted (say ~ko:"그림 생성 결과 미확인" ~en:"Painting outcome unconfirmed")
          | Some {phase = Scene_error reason; _} -> line muted (Say.resolve lang reason)
          | Some {phase = Loading_scene (Checking | Rechecking _ | Fetching_image _) | Painted_scene; _} | None ->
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
