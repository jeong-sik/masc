open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers
module Inspection = Sandbox_inspection
module Sandbox = Masc_tui_screens_core.Render_util

let shim_compact_badge ~lang = function
  | Wire_infra.Shim_matched _ ->
      ( Glyph.Check_mark
      , Theme.Status_ok
      , Say.resolve lang (Say.make ~ko:"일치" ~en:"match") )
  | Wire_infra.Shim_mismatch _ ->
      ( Glyph.Warning_triangle
      , Theme.Status_attention
      , Say.resolve lang (Say.make ~ko:"불일치" ~en:"mismatch") )
  | Wire_infra.Shim_undeclared ->
      (Glyph.Missing_absent, Theme.Status_historical, "—")
  | Wire_infra.Shim_unavailable _ ->
      ( Glyph.Live_failing
      , Theme.Status_critical
      , Say.resolve lang (Say.make ~ko:"불가" ~en:"unavail") )

(* [Volume_invalid] says that the server could not name the volume, not that the
   volume is damaged. *)
let volumes_not_identified n =
  Say.make
    ~ko:(Printf.sprintf "확인하지 못한 볼륨 %d개" n)
    ~en:(Printf.sprintf "%d volumes not identified" n)

let volume_is_invalid = function
  | Wire_infra.Volume_invalid _ -> true
  | Wire_infra.Volume_declared _ -> false

let format_storage_gib (bytes : int64) =
  let gib = Int64.to_float bytes /. 1073741824.0 in
  if not (Float.is_finite gib) then Glyph.to_utf8 Glyph.Missing_unreported
  else if gib >= 1024.0 then Printf.sprintf "%.1f TiB" (gib /. 1024.0)
  else Printf.sprintf "%.1f GiB" gib

let render_disk_bar ~width pct =
  let w = Int.max 0 width in
  if w = 0 then ""
  else
    let clamped =
      if not (Float.is_finite pct) then 0.0
      else Float.max 0.0 (Float.min 100.0 pct)
    in
    let filled =
      Int.max 0
        (Int.min w
           (int_of_float (Float.round (clamped /. 100.0 *. float_of_int w))))
    in
    let empty = w - filled in
    let buf = Buffer.create (w * 3) in
    for _ = 1 to filled do
      Buffer.add_string buf "█"
    done;
    for _ = 1 to empty do
      Buffer.add_string buf "░"
    done;
    Buffer.contents buf

let disk_gauge_summary ~lang ~bar_w (hs : Wire_infra.host_storage_summary) =
  let recent_enospc = Wire_infra.host_storage_has_recent_enospc hs in
  let tone =
    if Wire_infra.host_storage_is_critical hs then Some Theme.Status_critical
    else if Wire_infra.host_storage_is_alert hs then Some Theme.Status_attention
    else Some Theme.Status_ok
  in
  let text =
    match hs.probe_error with
    | Some err ->
        Printf.sprintf "%s %s: %s"
          (Glyph.to_utf8 Glyph.Warning_triangle)
          (Say.resolve lang (Say.make ~ko:"디스크 오류" ~en:"Disk err"))
          err
    | None ->
        let bar_prefix =
          match hs.capacity_percent with
          | Some pct when bar_w >= 4 -> render_disk_bar ~width:bar_w pct ^ " "
          | Some _ | None -> ""
        in
        let bytes_part =
          match (hs.available_bytes, hs.total_bytes) with
          | Some avail, Some total ->
              Printf.sprintf "%s / %s"
                (format_storage_gib avail)
                (format_storage_gib total)
          | Some avail, None ->
              Printf.sprintf "%s %s"
                (format_storage_gib avail)
                (Say.resolve lang (Say.make ~ko:"여유" ~en:"free"))
          | None, Some total -> format_storage_gib total
          | None, None ->
              Say.resolve lang (Say.make ~ko:"디스크" ~en:"Disk")
        in
        let pct_part =
          match hs.capacity_percent with
          | Some pct ->
              Printf.sprintf " (%.0f%% %s)" pct
                (Say.resolve lang (Say.make ~ko:"사용" ~en:"used"))
          | None -> ""
        in
        let enospc_part =
          if recent_enospc then
            Printf.sprintf " · %s ENOSPC ×%d"
              (Glyph.to_utf8 Glyph.Warning_triangle)
              hs.enospc_observations
          else if hs.enospc_observations > 0 then
            Printf.sprintf " · ENOSPC hist ×%d" hs.enospc_observations
          else ""
        in
        bar_prefix ^ bytes_part ^ pct_part ^ enospc_part
  in
  (text, tone)

let cleanup_notice ~lang keepers =
  Printf.sprintf "%s %s %d · %s"
    (Glyph.to_utf8 Glyph.Warning_triangle)
    (Say.resolve lang
       (Say.make ~ko:"저장 공간 정리 확인" ~en:"Storage cleanup to check"))
    (List.length keepers)
    (String.concat ", " keepers)

type sandbox_col_kind =
  | Sbox_core
  | Sbox_rtt
  | Sbox_host_pool
  | Sbox_network
  | Sbox_shim_acct
  | Sbox_fail24

let tagged_sandbox_columns : (sandbox_col_kind * Table.column) list =
  [
    ( Sbox_core
    , {
        id = "keeper";
        header = Say.make ~ko:"Keeper" ~en:"Keeper";
        priority = 0;
        min_width = 12;
        max_width = None;
        weight = 3;
        align = Table.Left;
      } );
    ( Sbox_core
    , {
        id = "backend";
        header = Say.make ~ko:"백엔드" ~en:"Backend";
        priority = 1;
        min_width = 6;
        max_width = Some 16;
        weight = 1;
        align = Table.Left;
      } );
    ( Sbox_core
    , {
        id = "status";
        header = Say.make ~ko:"상태" ~en:"State";
        priority = 0;
        min_width = 7;
        max_width = Some 20;
        weight = 1;
        align = Table.Left;
      } );
    ( Sbox_rtt
    , {
        id = "rtt";
        header = Say.make ~ko:"RTT" ~en:"RTT";
        priority = 2;
        min_width = 6;
        max_width = Some 7;
        weight = 1;
        align = Table.Right;
      } );
    ( Sbox_host_pool
    , {
        id = "host_pool";
        header = Say.make ~ko:"호스트/풀" ~en:"Host/Pool";
        priority = 1;
        min_width = 10;
        max_width = Some 20;
        weight = 2;
        align = Table.Left;
      } );
    ( Sbox_network
    , {
        id = "network";
        header = Say.make ~ko:"네트워크" ~en:"Net";
        priority = 3;
        min_width = 8;
        max_width = Some 9;
        weight = 1;
        align = Table.Left;
      } );
    ( Sbox_shim_acct
    , {
        id = "shim_acct";
        header = Say.make ~ko:"심/계정" ~en:"Shim/Acct";
        priority = 2;
        min_width = 9;
        max_width = Some 13;
        weight = 2;
        align = Table.Left;
      } );
    ( Sbox_fail24
    , {
        id = "fail24";
        header = Say.make ~ko:"24h 실패" ~en:"24h Fail";
        priority = 1;
        min_width = 8;
        max_width = Some 9;
        weight = 1;
        align = Table.Right;
      } );
  ]

let sandbox_table_columns_for ~(entries : Infra_store.sandbox_row list) :
    Table.column list =
  let has_rtt, has_host_pool, has_network, has_shim_acct, has_fail24 =
    List.fold_left
      (fun (rtt, hp, net, shim, fail24) row ->
        match row with
        | Infra_store.Declared _ -> (rtt, hp, net, shim, fail24)
        | Infra_store.Reported entry | Infra_store.Retained entry ->
            let m = Inspection.metrics entry in
            let fail24 =
              fail24 || Wire_infra.tool_metrics_need_notice m
              || (match m with
                 | Tools_measured measurement -> measurement.calls > 0
                 | Tools_unobserved _ -> false)
            in
            (match entry with
            | Wire_infra.Sandbox_microvm _ ->
                (rtt, true, true, true, fail24)
            | Wire_infra.Sandbox_ssh_keeper { pool; _ } ->
                let has_reach_rtt =
                  match pool.reachability with
                  | Wire_infra.Ssh_reachable _ -> true
                  | Wire_infra.Ssh_probe_pending
                  | Wire_infra.Ssh_unreachable _ ->
                      false
                in
                (rtt || has_reach_rtt, true, net, true, fail24)
            | Wire_infra.Sandbox_ssh_unbound u ->
                (rtt, hp || Option.is_some u.remote_endpoint, net, shim, fail24)
            | Wire_infra.Sandbox_docker _ -> (rtt, hp, true, shim, fail24)))
      (false, false, false, false, false)
      entries
  in
  List.filter_map
    (fun (kind, col) ->
      match kind with
      | Sbox_core -> Some col
      | Sbox_rtt -> if has_rtt then Some col else None
      | Sbox_host_pool -> if has_host_pool then Some col else None
      | Sbox_network -> if has_network then Some col else None
      | Sbox_shim_acct -> if has_shim_acct then Some col else None
      | Sbox_fail24 -> if has_fail24 then Some col else None)
    tagged_sandbox_columns

let draw_quiet_empty_groups grid ~(rect : Rect.t) ~(theme : Theme.t) ~lang
    ~bg ~prefix groups =
  if Rect.is_empty rect || groups = [] then ()
  else
    let st = H.whisper_style ~theme ~bg ~italic:false () in
    Cell_grid.fill_rect ~clip:rect grid ~rect ~style:st ();
    let joined =
      groups |> List.map (Say.resolve lang) |> String.concat " · "
    in
    let line = Printf.sprintf "%s · %s" (Say.resolve lang prefix) joined in
    ignore
      (H.put_clipped ~grid ~clip:rect ~x:(rect.x + 1) ~y:rect.y
         ~max_w:(Int.max 0 (rect.w - 2))
         ~style:st line)

let rec zip_iter f xs ys =
  match (xs, ys) with
  | x :: xs', y :: ys' ->
      f x y;
      zip_iter f xs' ys'
  | [], _ | _, [] -> ()

let render_sandboxes ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let inf = model.infra in
  let zoomed = Model.is_zoomed_active model in
  let obs = Infra_store.sandbox_observation inf in
  let wide = H.is_wide_split rect in
  let snap_layout_opt =
    match obs with
    | Observed.Value { data = snap; _ } ->
        Some
          ( snap
          , Inspection.ssh_catalog_unavailable snap
          , Inspection.summary_layout ~wide snap )
    | Observed.Loading _ | Observed.Absent | Observed.Unreported
    | Observed.Failed _ ->
        None
  in
  let top_h =
    Inspection.summary_height ~wide inf
  in
  let top_rect, body_rect =
    if zoomed then (Rect.empty, rect)
    else
      match Layout.split_v_bp bp rect [ Layout.Fixed top_h; Layout.Flex 1 ] with
      | [ a; b ] -> (a, b)
      | _ -> (Rect.empty, rect)
  in
  (* Top summary cards with D5 progressive disclosure *)
  (match (obs, snap_layout_opt) with
   | Observed.Value _, Some (snap, catalog_unavailable, layout) ->
       let catalog_notice =
         Say.resolve lang
           (Say.make ~ko:"SSH 설정을 읽지 못함" ~en:"SSH catalog unavailable")
       in
       let invalid_vols =
         List.filter
           (fun (g : Wire_infra.microvm_guest) -> volume_is_invalid g.volume)
           snap.microvm_guests
       in
       let quiet_prefix =
         Say.make ~ko:"비어 있는 그룹" ~en:"Empty groups"
       in
       if
         (not layout.show_microvm_card)
         && (not layout.show_ssh_card)
         && (not layout.show_storage_card)
       then
         draw_quiet_empty_groups grid ~rect:top_rect ~theme ~lang
           ~bg:theme.surface_0 ~prefix:quiet_prefix layout.quiet_empty_groups
       else if wide then begin
         let cards_rect, quiet_rect =
           if layout.quiet_empty_groups = [] || top_rect.h <= 1 then
             (top_rect, Rect.empty)
           else Rect.split_v top_rect ~top_h:(top_rect.h - 1)
         in
         let draw_microvm_card c1 =
           let unreported, unavailable =
             List.fold_left
               (fun (missing, failed) (g : Wire_infra.microvm_guest) ->
                 match g.shim_parity with
                 | Wire_infra.Shim_unavailable _ -> missing, failed + 1
                 | Wire_infra.Shim_undeclared -> missing + 1, failed
                 | Wire_infra.Shim_matched _ | Wire_infra.Shim_mismatch _ ->
                     missing, failed)
               (0, 0) snap.microvm_guests
           in
           let shim_badge =
             if snap.microvm_shim_mismatch > 0 then
               H.make_badge ~glyph:Glyph.Warning_triangle
                 ~tone:Theme.Status_attention
                 (Printf.sprintf "%d mismatch" snap.microvm_shim_mismatch)
             else if unavailable > 0 then
               H.make_badge ~glyph:Glyph.Live_failing
                 ~tone:Theme.Status_critical
                 (Say.resolve lang (Say.make ~ko:"심 불가" ~en:"shim unavail"))
             else if unreported = 0 && snap.microvm_guests <> [] then
               H.make_badge ~glyph:Glyph.Check_mark ~tone:Theme.Status_ok
                 (Say.resolve lang (Say.make ~ko:"심 일치" ~en:"shim match"))
             else
               H.make_badge ~glyph:Glyph.Missing_absent
                 ~tone:Theme.Status_historical
                 (Say.resolve lang (Say.make ~ko:"심 미보고" ~en:"shim unreported"))
           in
           let i1 =
             Card.draw ~cache grid ~rect:c1 ~theme
               (H.card_spec ~badge:shim_badge
                  (Printf.sprintf "microVM (%d)" snap.microvm_declared))
             |> H.pad_content ~bp
           in
           if not (Rect.is_empty i1) then begin
             let y = ref i1.y and bot = Rect.bottom i1 in
             let bg = Color.of_rgb theme.surface_1 in
             if !y < bot then begin
               let run_glyph =
                 if snap.microvm_running > 0 then Glyph.Live_healthy
                 else Glyph.Live_idle
               in
               let run_txt =
                 Printf.sprintf "%s %d/%d running · %d .sock"
                   (Glyph.to_utf8 run_glyph) snap.microvm_running
                   snap.microvm_declared snap.microvm_sockets_present
               in
               let run_style =
                 if snap.microvm_running > 0 then H.anchor_style ~theme ()
                 else H.secondary_style ~theme ()
               in
               let bw = if i1.w >= 34 && snap.microvm_declared > 0 then 6 else 0 in
               ignore
                 (H.put_clipped ~grid ~clip:i1 ~x:i1.x ~y:!y
                    ~max_w:(i1.w - if bw > 0 then bw + 1 else 0)
                    ~style:run_style run_txt);
               if bw > 0 then
                 ignore
                   (Chart.draw_ratio_bar_run ~clip:i1 grid
                      ~x:(Rect.right i1 - bw) ~y:!y ~width:bw ~theme ~bg
                      ~unicode:true ~gradient:Chart.Gradient.Efficiency
                      ~ratio:
                        (float_of_int snap.microvm_running
                        /. float_of_int snap.microvm_declared));
               incr y
             end;
             if !y < bot then begin
               let vt, vg, vtxt =
                 if invalid_vols = [] then
                   ( Theme.Status_historical
                   , Glyph.Missing_absent
                   , Say.resolve lang
                       (Say.make
                         ~ko:(Printf.sprintf "선언된 볼륨 %d개" (List.length snap.microvm_guests))
                         ~en:(Printf.sprintf "%d volumes declared" (List.length snap.microvm_guests))) )
                 else
                   let names =
                     invalid_vols
                     |> List.map (fun (g : Wire_infra.microvm_guest) -> g.keeper)
                     |> List.take 2 |> String.concat ", "
                   in
                   ( Theme.Status_attention
                   , Glyph.Warning_triangle
                   , Printf.sprintf "%s · %s"
                       (Say.resolve lang (volumes_not_identified (List.length invalid_vols)))
                       names )
               in
               ignore
                 (H.put_clipped ~grid ~clip:i1 ~x:i1.x ~y:!y ~max_w:i1.w
                    ~style:(H.status_style ~theme vt)
                    (Glyph.to_utf8 vg ^ " " ^ vtxt));
               incr y
             end;
             if !y < bot then begin
               let inherited, none, policy =
                 List.fold_left
                   (fun (i, n, p) (g : Wire_infra.microvm_guest) ->
                     match g.network_mode with
                     | Wire_infra.Net_inherit -> i + 1, n, p
                     | Wire_infra.Net_none -> i, n + 1, p
                     | Wire_infra.Net_policy -> i, n, p + 1)
                   (0, 0, 0) snap.microvm_guests
               in
               ignore
                 (H.put_clipped ~grid ~clip:i1 ~x:i1.x ~y:!y ~max_w:i1.w
                    ~style:(H.whisper_style ~theme ())
                    (Printf.sprintf "Net · %d inherit · %d none · %d policy"
                       inherited none policy))
             end
           end
         in
         let draw_ssh_card c2 =
           (* Card 2: remote_ssh Shared Pools — real observed RTT, ZERO synthetic sparklines *)
           let ssh_badge =
             if catalog_unavailable then
               H.make_badge ~glyph:Glyph.Warning_triangle ~tone:Theme.Status_attention catalog_notice
             else if snap.ssh_unbound_keepers_count > 0 then
               H.make_badge ~glyph:Glyph.Warning_triangle
                 ~tone:Theme.Status_attention
                 (Printf.sprintf "%d unresolved" snap.ssh_unbound_keepers_count)
             else
               H.make_badge ~tone:Theme.Status_historical
                 (Printf.sprintf "%d pools" snap.ssh_pools_count)
           in
           let i2 =
             Card.draw ~cache grid ~rect:c2 ~theme
               (H.card_spec ~badge:ssh_badge
                  (if catalog_unavailable then "remote_ssh Pools"
                   else Printf.sprintf "remote_ssh Pools (%d)" snap.ssh_keepers_count))
             |> H.pad_content ~bp
           in
           if not (Rect.is_empty i2) then begin
             let y = ref i2.y and bot = Rect.bottom i2 in
             let bg = Color.of_rgb theme.surface_1 in
             List.iter
               (fun (p : Wire_infra.ssh_pool) ->
                 if !y < bot then begin
                   let rg, rt_tok, rtt_s =
                     match p.reachability with
                     | Wire_infra.Ssh_reachable { rtt_ms; _ } ->
                         ( Glyph.Live_healthy
                         , Theme.Status_ok
                         , Format_val.format_value Format_val.Milliseconds rtt_ms )
                     | Wire_infra.Ssh_unreachable _ ->
                         (Glyph.Live_failing, Theme.Status_critical, "down")
                     | Wire_infra.Ssh_probe_pending ->
                         (Glyph.Transport_reconnecting, Theme.Status_active, "probe")
                   in
                   let sess_s =
                     let obs_s =
                       Format_val.format_observed Format_val.Count
                         (Observed.map float_of_int p.active_sessions)
                         ~lang
                     in
                     if Observed.is_value p.active_sessions then
                       Printf.sprintf "%s/%d" obs_s p.max_sessions
                     else if p.max_sessions > 0 && i2.w >= 40 then
                       Printf.sprintf "%s (max %d)" obs_s p.max_sessions
                     else obs_s
                   in
                   let sess_ratio_opt =
                     match Observed.to_option p.active_sessions with
                     | Some active when p.max_sessions > 0 ->
                         Some (float_of_int active /. float_of_int p.max_sessions)
                     | Some _ | None -> None
                   in
                   let stats_txt = Printf.sprintf "%s · %s" rtt_s sess_s in
                   let stats_w = Grapheme.display_width stats_txt in
                   let pool_name_txt =
                     Printf.sprintf "%s %s" (Glyph.to_utf8 rg) p.pool_name
                   in
                   let pool_name_w = Grapheme.display_width pool_name_txt in
                   let bar_w =
                     if
                       Option.is_some sess_ratio_opt
                       && i2.w >= pool_name_w + stats_w + 7
                       && i2.w - (stats_w + 6) >= 7
                     then 5
                     else 0
                   in
                   let right_block =
                     stats_w + if bar_w > 0 then bar_w + 1 else 0
                   in
                   let min_name_w = Int.min 6 i2.w in
                   let name_w = Int.max min_name_w (i2.w - right_block - 1) in
                   ignore
                     (H.put_clipped ~grid ~clip:i2 ~x:i2.x ~y:!y ~max_w:name_w
                        ~style:(H.status_style ~theme rt_tok)
                        pool_name_txt);
                   let stats_x =
                     Int.max (i2.x + name_w + 1) (Rect.right i2 - right_block)
                   in
                   let bar_reserve = if bar_w > 0 then bar_w + 1 else 0 in
                   let avail_stats_w =
                     Int.max 0 (Rect.right i2 - bar_reserve - stats_x)
                   in
                   if avail_stats_w > 0 then
                     ignore
                       (H.put_clipped ~grid ~clip:i2 ~x:stats_x ~y:!y
                          ~max_w:(Int.min stats_w avail_stats_w)
                          ~style:(H.anchor_style ~theme ()) stats_txt);
                   (match sess_ratio_opt with
                    | Some ratio when bar_w > 0 ->
                        ignore
                          (Chart.draw_ratio_bar_run ~clip:i2 grid
                             ~x:(Rect.right i2 - bar_w) ~y:!y ~width:bar_w ~theme
                             ~bg ~unicode:true ~gradient:Chart.Gradient.Thermal
                             ~ratio)
                    | Some _ | None -> ());
                   incr y;
                   if !y < bot then begin
                     ignore
                       (H.put_clipped ~grid ~clip:i2 ~x:i2.x ~y:!y ~max_w:i2.w
                          ~style:(H.whisper_style ~theme ())
                          (Printf.sprintf "  %s:%d · %s (%d accts)" p.host p.port
                             p.unix_user (List.length p.accounts)));
                     incr y
                   end
                 end)
               (List.take 2 snap.ssh_pools);
             if snap.ssh_unbound_keepers_count > 0 && !y < bot then
               ignore
                 (H.put_clipped ~grid ~clip:i2 ~x:i2.x ~y:!y ~max_w:i2.w
                    ~style:(H.status_style ~theme Theme.Status_attention)
                    (Printf.sprintf "%s %d unresolved keepers"
                       (Glyph.to_utf8 Glyph.Warning_triangle)
                       snap.ssh_unbound_keepers_count))
           end
         in
         let draw_storage_card c3 =
           (* Card 3: Host Storage & 24h Errors *)
           let i3 =
             Card.draw ~cache grid ~rect:c3 ~theme
               (H.card_spec
                  (Say.resolve lang
                     (Say.make ~ko:"호스트 스토리지 · 24h 오류"
                        ~en:"Host Storage & 24h Errors")))
             |> H.pad_content ~bp
           in
           if not (Rect.is_empty i3) then begin
             let y = ref i3.y and bot = Rect.bottom i3 in
             let hs_opt = Wire_infra.host_storage_of_snapshot snap in
             if !y < bot then begin
               let storage_s, storage_style =
                 match hs_opt with
                 | Some hs ->
                     let bar_w =
                       if i3.w >= 42 then 8 else if i3.w >= 32 then 6 else 0
                     in
                     let txt, tone_opt =
                       disk_gauge_summary ~lang ~bar_w hs
                     in
                     let st =
                       match tone_opt with
                       | Some t -> H.status_style ~theme t
                       | None -> H.text_style ~theme ()
                     in
                     (txt, st)
                 | None -> (
                     match snap.host_storage with
                     | Some j ->
                         let kvs = H.json_kv_summary j in
                         let txt =
                           if kvs = [] then Glyph.to_utf8 Glyph.Missing_absent
                           else
                             kvs |> List.take 2
                             |> List.map (fun (k, v) -> k ^ ": " ^ v)
                             |> String.concat " · "
                         in
                         (txt, H.text_style ~theme ())
                     | None ->
                         ( Say.resolve lang
                             (Say.make ~ko:"스토리지: 미보고" ~en:"Storage: Unreported"),
                           H.text_style ~theme () ))
               in
               ignore
                 (H.put_clipped ~grid ~clip:i3 ~x:i3.x ~y:!y ~max_w:i3.w
                    ~style:storage_style storage_s);
               incr y
             end;
             if !y < bot then begin
               let row2_s, row2_style =
                 match hs_opt with
                 | Some hs
                   when Wire_infra.host_storage_has_recent_enospc hs ->
                     let mount_s =
                       match hs.mounted_on with
                       | Some m -> " · " ^ m
                       | None -> ""
                     in
                     ( Printf.sprintf "%s ENOSPC ×%d%s"
                         (Glyph.to_utf8 Glyph.Warning_triangle)
                         hs.enospc_observations mount_s,
                       H.status_style ~theme Theme.Status_critical )
                 | Some hs when hs.enospc_observations > 0 ->
                     let mount_s =
                       match hs.mounted_on with
                       | Some m -> " · " ^ m
                       | None -> ""
                     in
                     ( Printf.sprintf "ENOSPC hist ×%d%s"
                         hs.enospc_observations mount_s,
                       H.secondary_style ~theme () )
                 | Some _ | None ->
                     let gc_s =
                       match snap.volume_gc_report with
                       | Some j ->
                           let kvs = H.json_kv_summary j in
                           if kvs = [] then "GC · —"
                           else
                             "GC "
                             ^ (kvs |> List.take 2
                               |> List.map (fun (k, v) -> k ^ "=" ^ v)
                               |> String.concat " ")
                       | None ->
                           Printf.sprintf "Docker: %d keepers" snap.docker_keepers_count
                     in
                     (gc_s, H.secondary_style ~theme ())
               in
               ignore
                 (H.put_clipped ~grid ~clip:i3 ~x:i3.x ~y:!y ~max_w:i3.w
                    ~style:row2_style row2_s);
               incr y
             end;
             if !y < bot then begin
               let total, tone = Inspection.summary ~lang snap.fleet_metrics_24h in
               let classes =
                 match snap.fleet_metrics_24h with
                 | Tools_unobserved _ -> []
                 | Tools_measured m ->
                     Tool_failure_display.(rows ~compact:true (of_sandbox m))
                     |> List.filter_map (fun (label, count, _) ->
                          if count = 0 then None else Some (Printf.sprintf "%s %d" label count))
               in
               ignore
                 (H.put_clipped ~grid ~clip:i3 ~x:i3.x ~y:!y ~max_w:i3.w
                    ~style:(H.status_style ~theme tone) (String.concat " · " (total :: classes)));
               incr y
             end;
             (match Inspection.cleanup_to_check snap.cleanup with
              | [] -> ()
              | keepers ->
                  if !y < bot then begin
                    ignore
                      (H.put_clipped ~grid ~clip:i3 ~x:i3.x ~y:!y ~max_w:i3.w
                         ~style:(H.status_style ~theme Theme.Status_attention)
                         (cleanup_notice ~lang keepers));
                    incr y
                  end);
             if snap.unobserved_reasons <> [] && !y < bot then
               ignore
                 (H.put_clipped ~grid ~clip:i3 ~x:i3.x ~y:!y ~max_w:i3.w
                    ~style:(H.whisper_style ~theme ())
                    (Printf.sprintf "Unobserved: %d scopes"
                       (List.length snap.unobserved_reasons)))
           end
         in
         let active_drawers =
           let vm = if layout.show_microvm_card then [ draw_microvm_card ] else [] in
           let ssh = if layout.show_ssh_card then [ draw_ssh_card ] else [] in
           let st = if layout.show_storage_card then [ draw_storage_card ] else [] in
           if layout.storage_first then st @ vm @ ssh else vm @ ssh @ st
         in
         let card_rects =
           Layout.split_h_bp bp cards_rect
             (List.map (fun _ -> Layout.Flex 1) active_drawers)
         in
         zip_iter (fun draw r -> draw r) active_drawers card_rects;
         draw_quiet_empty_groups grid ~rect:quiet_rect ~theme ~lang
           ~bg:theme.surface_0 ~prefix:quiet_prefix layout.quiet_empty_groups
       end
       else begin
         (* Compact Pools summary card consuming the same layout plan *)
         let ci =
           Card.draw ~cache grid ~rect:top_rect ~theme
             (H.card_spec
                (Say.resolve lang
                   (Say.make ~ko:"샌드박스 풀 요약" ~en:"Sandbox Pools")))
           |> H.pad_content ~bp
         in
         if not (Rect.is_empty ci) then begin
           let y = ref ci.y and bot = Rect.bottom ci in
           let draw_compact_vm () =
             if layout.show_microvm_card && !y < bot then begin
               let volume_summary =
                 let n = List.length invalid_vols in
                 if n = 0 then
                   Printf.sprintf "%d volumes declared"
                     (List.length snap.microvm_guests)
                 else Say.resolve lang (volumes_not_identified n)
               in
               ignore
                 (H.put_clipped ~grid ~clip:ci ~x:ci.x ~y:!y ~max_w:ci.w
                    ~style:(H.text_style ~theme ())
                    (Printf.sprintf
                       "microVM: %d/%d live · .sock %d · shim mis %d · %s"
                       snap.microvm_running snap.microvm_declared
                       snap.microvm_sockets_present snap.microvm_shim_mismatch
                       volume_summary));
               incr y
             end
           in
           let draw_compact_ssh () =
             if
               (layout.show_ssh_card || snap.docker_keepers_count > 0)
               && !y < bot
             then begin
               let line =
                 if layout.show_ssh_card then
                   let pool_tokens =
                     List.map
                       (fun (p : Wire_infra.ssh_pool) ->
                         let rtt =
                           match p.reachability with
                           | Wire_infra.Ssh_reachable { rtt_ms; _ } ->
                               Format_val.format_value Format_val.Milliseconds
                                 rtt_ms
                           | Wire_infra.Ssh_unreachable _ -> "down"
                           | Wire_infra.Ssh_probe_pending -> "probe"
                         in
                         Printf.sprintf "%s(%s)" p.pool_name rtt)
                       snap.ssh_pools
                   in
                   let prefix =
                     if catalog_unavailable then ""
                     else
                       Printf.sprintf "SSH(%d/%d): " snap.ssh_keepers_count
                         snap.ssh_unbound_keepers_count
                   in
                   let suffix =
                     if snap.docker_keepers_count > 0 then
                       Printf.sprintf " · Docker %d" snap.docker_keepers_count
                     else ""
                   in
                   let pools_s =
                     if catalog_unavailable then catalog_notice
                     else if pool_tokens = [] then
                       Glyph.to_utf8 Glyph.Missing_absent
                     else String.concat " · " pool_tokens
                   in
                   prefix ^ pools_s ^ suffix
                 else Printf.sprintf "Docker: %d" snap.docker_keepers_count
               in
               ignore
                 (H.put_clipped ~grid ~clip:ci ~x:ci.x ~y:!y ~max_w:ci.w
                    ~style:(H.secondary_style ~theme ())
                    line);
               incr y
             end
           in
           let draw_compact_storage () =
             if layout.show_storage_card && !y < bot then
               let hs_opt = Wire_infra.host_storage_of_snapshot snap in
               let storage_line_opt =
                 match hs_opt with
                 | Some hs ->
                     let bar_w = if ci.w >= 44 then 8 else 6 in
                     let txt, tone_opt = disk_gauge_summary ~lang ~bar_w hs in
                     let style =
                       match tone_opt with
                       | Some t -> H.status_style ~theme t
                       | None -> H.text_style ~theme ()
                     in
                     let enospc_s =
                       if Wire_infra.host_storage_has_recent_enospc hs then
                         Printf.sprintf "%s ENOSPC ×%d · "
                           (Glyph.to_utf8 Glyph.Warning_triangle)
                           hs.enospc_observations
                       else ""
                     in
                     Some (enospc_s ^ "Disk " ^ txt, style)
                 | None -> (
                     match snap.host_storage with
                     | Some j ->
                         let kvs = H.json_kv_summary j in
                         let txt =
                           if kvs = [] then Glyph.to_utf8 Glyph.Missing_absent
                           else
                             kvs |> List.take 2
                             |> List.map (fun (k, v) -> k ^ ": " ^ v)
                             |> String.concat " · "
                         in
                         Some ("Disk " ^ txt, H.text_style ~theme ())
                     | None -> (
                         match snap.volume_gc_report with
                         | Some j ->
                             let kvs = H.json_kv_summary j in
                             if kvs = [] then None
                             else
                               Some
                                 ( "GC "
                                   ^ (kvs |> List.take 2
                                     |> List.map (fun (k, v) -> k ^ "=" ^ v)
                                     |> String.concat " ")
                                 , H.secondary_style ~theme () )
                         | None -> None))
               in
               match storage_line_opt with
               | None -> ()
               | Some (txt, style) ->
                   ignore
                     (H.put_clipped ~grid ~clip:ci ~x:ci.x ~y:!y ~max_w:ci.w
                        ~style txt);
                   incr y
           in
           let draw_notices () =
             List.iter (fun notice ->
               if !y < bot then begin
                 let txt, style = match notice with
                   | `Tools metrics ->
                     let text, tone = Inspection.summary ~lang metrics in
                     text, H.status_style ~theme tone
                   | `Cleanup keepers ->
                     cleanup_notice ~lang keepers,
                     H.status_style ~theme Theme.Status_attention
                   | `Scopes count ->
                     Printf.sprintf "Unobserved: %d scopes" count, H.whisper_style ~theme ()
                 in
                 ignore (H.put_clipped ~grid ~clip:ci ~x:ci.x ~y:!y ~max_w:ci.w ~style txt);
                 incr y
               end)
               (Inspection.compact_notices snap)
           in
           let draw_compact_quiet () =
             if layout.quiet_empty_groups <> [] && !y < bot then begin
               let quiet_rect =
                 Rect.make ~x:ci.x ~y:!y ~w:ci.w ~h:1
               in
               draw_quiet_empty_groups grid ~rect:quiet_rect ~theme ~lang
                 ~bg:theme.surface_1 ~prefix:quiet_prefix
                 layout.quiet_empty_groups;
               incr y
             end
           in
           let drawers =
             if layout.storage_first then
               [
                 draw_compact_storage;
                 draw_notices;
                 draw_compact_vm;
                 draw_compact_ssh;
                 draw_compact_quiet;
               ]
             else
               [
                 draw_notices;
                 draw_compact_vm;
                 draw_compact_ssh;
                 draw_compact_storage;
                 draw_compact_quiet;
               ]
           in
           List.iter (fun f -> f ()) drawers
         end
       end
   | ( ( Observed.Loading _
       | Observed.Absent
       | Observed.Unreported
       | Observed.Failed _ ) as obs
     , _ )
   | (Observed.Value _ as obs), None ->
       let ci =
         Card.draw ~cache grid ~rect:top_rect ~theme
           (H.card_spec
              (Say.resolve lang (Say.make ~ko:"샌드박스 풀" ~en:"Sandbox Pools")))
         |> H.pad_content ~bp
       in
       (match obs with
        | Observed.Absent ->
            H.draw_empty_notice ~grid ~rect:ci ~theme
              (Say.resolve lang
                 (Say.make ~ko:"목록은 Keeper 등록 정보에서 가져오며 상세 관측은 따로 조회합니다"
                    ~en:"Roster assignments with separate Keeper observations."))
        | Observed.Loading _ | Observed.Unreported | Observed.Failed _ | Observed.Value _ ->
            H.draw_observed_placeholder ~grid ~rect:ci ~theme ~lang obs));
  let view = Infra_store.sandbox_view ~fleet:model.fleet inf in
  let entries = view.entries in
  let sel_entry = Option.map snd view.selected in
  let tbl_rect, insp_rect =
    if zoomed then (Rect.empty, body_rect)
    else if H.is_wide_split body_rect then
      match
        Layout.split_h_bp bp body_rect
          [
            Layout.Ratio
              (Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w
                 ~base:0.60 model);
            Layout.Flex 1;
          ]
      with
      | [ l; r ] -> (l, r)
      | _ -> (body_rect, Rect.empty)
    else (body_rect, Rect.empty)
  in
  let tbl_inner =
    Card.draw ~cache grid ~rect:tbl_rect ~theme
      (H.card_spec ~focused:(Pane_focus.pane_focused model 0)
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[Enter/z] 확대 · [o] Keeper · [S] SSH 풀"
                 ~en:"[Enter/z] Zoom · [o] Keeper · [S] SSH Pools"))
         (Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "Keeper 샌드박스 플릿 (%d)" (List.length entries))
               ~en:(Printf.sprintf "Keeper Sandbox Fleet (%d)" (List.length entries)))))
  in
  if not (Rect.is_empty tbl_inner) then begin
    if view.filtered_out then
      H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp tbl_inner) ~theme
        (Say.resolve lang
           (Say.make ~ko:"필터에 일치하는 샌드박스 없음"
              ~en:"No sandboxes match filter"))
    else if entries = [] then
      (match snap_layout_opt with
       | Some (_, _, layout) when layout.quiet_empty_groups <> [] ->
           draw_quiet_empty_groups grid ~rect:(H.pad_content ~bp tbl_inner)
             ~theme ~lang ~bg:theme.surface_1
             ~prefix:(Say.make ~ko:"비어 있는 샌드박스" ~en:"No active sandboxes")
             layout.quiet_empty_groups
       | Some _ | None ->
           H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp tbl_inner)
             ~theme ~lang inf.sandboxes)
    else
      let columns = sandbox_table_columns_for ~entries in
      let fail_cell = function
        | Wire_infra.Tools_unobserved _ ->
            Table.text_cell ~fg:(Color.of_rgb theme.status_attention)
              (Glyph.to_utf8 Glyph.Missing_unreported)
        | Wire_infra.Tools_measured m ->
            let settled = m.calls - m.deferred in
            let text =
              if m.calls = 0 then Say.resolve lang (Say.make ~ko:"호출 0" ~en:"idle")
              else if settled = 0 then Say.resolve lang (Say.make ~ko:"보류" ~en:"deferred")
              else Printf.sprintf "%d/%d" m.failures settled
            in
            let text =
              match m.coverage with
              | All_recorded -> text
              | Attributed_only ->
                  Say.resolve lang (Say.make ~ko:"일부" ~en:"part") ^ " " ^ text
            in
            if m.failures = 0 then
              Table.text_cell ~fg:(Color.of_rgb theme.text_muted) text
            else Table.text_cell ~fg:(Color.of_rgb theme.status_attention) ~attrs:Attr.bold text
      in
      let row_of_entry row =
        let keeper = Infra_store.sandbox_row_keeper row in
        let status = Sandbox.sandbox_status ~lang row in
        let details =
          match row with
          | Infra_store.Declared _ -> []
          | Infra_store.Reported entry | Infra_store.Retained entry ->
              let cells =
                match entry with
                | Wire_infra.Sandbox_microvm g ->
                    let glyph, tone, text = shim_compact_badge ~lang g.shim_parity in
                    [ "host_pool", Table.text_cell g.guest_name
                    ; "network", Table.text_cell (Inspection.network_mode g.network_mode)
                    ; "shim_acct", Table.Badge { glyph = Some glyph; text; tone } ]
                | Wire_infra.Sandbox_ssh_keeper { pool; _ } ->
                    let fields =
                      [ "host_pool", Table.text_cell pool.pool_name
                      ; "shim_acct", Table.text_cell pool.unix_user ]
                    in
                    (match pool.reachability with
                     | Wire_infra.Ssh_reachable { rtt_ms; _ } ->
                         ("rtt", Table.text_cell
                           (Format_val.format_value Format_val.Milliseconds rtt_ms)) :: fields
                     | Wire_infra.Ssh_probe_pending | Wire_infra.Ssh_unreachable _ -> fields)
                | Wire_infra.Sandbox_ssh_unbound u ->
                    Option.to_list
                      (Option.map (fun name -> "host_pool", Table.text_cell name) u.remote_endpoint)
                | Wire_infra.Sandbox_docker d ->
                    [ "network", Table.text_cell (Inspection.network_mode d.network_mode) ]
              in
              ("fail24", fail_cell (Inspection.metrics entry)) :: cells
        in
        let badge = Table.Badge { glyph = status.glyph; text = status.state; tone = status.tone } in
        { Table.id = keeper;
          cells = ("keeper", Table.text_cell keeper)
                  :: ("backend", Table.text_cell status.backend)
                  :: ("status", badge) :: details }
      in
      let rows = List.map row_of_entry entries in
      let col_gap = if tbl_inner.w >= 90 then 2 else 1 in
      ignore
        (Table.draw grid ~rect:tbl_inner ~theme ~caps:H.default_caps ~lang
           ~col_gap ~scroll:inf.scroll_offset ?selected:(Option.map fst view.selected)
           ~focused:(Pane_focus.pane_focused model 0) ~columns rows)
  end;
  if not (Rect.is_empty insp_rect) then
    Infra_sandbox_inspector_view.draw_sandbox_inspector ~scroll:inf.detail_scroll_offset ~grid ~cache
      ~rect:insp_rect ~theme ~bp ~lang ~model sel_entry (Infra_store.sandbox_observation inf)
      ~focused:(Pane_focus.detail_pane_focused ~detail_index:1 model)
