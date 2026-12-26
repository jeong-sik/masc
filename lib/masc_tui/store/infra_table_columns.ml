open Masc_tui_core
open Masc_tui_protocol
module Table = Masc_tui_ui.Table

let column = Table.column

let timeline =
  [
    column "time" ~header:(Say.make ~ko:"시각" ~en:"Time")
      ~priority:2 ~min_width:8 ~max_width:8 ~weight:1;
    column "src" ~header:(Say.make ~ko:"출처" ~en:"SRC")
      ~priority:1 ~min_width:4 ~max_width:5 ~weight:1;
    column "lvl" ~header:(Say.make ~ko:"종류" ~en:"Lvl")
      ~priority:1 ~min_width:4 ~max_width:5 ~weight:1;
    column "comp" ~header:(Say.make ~ko:"컴포넌트" ~en:"Comp")
      ~priority:3 ~min_width:8 ~max_width:14 ~weight:1;
    column "keeper" ~header:(Say.make ~ko:"Keeper" ~en:"Keeper")
      ~priority:1 ~min_width:14 ~max_width:22 ~weight:2;
    column "summary" ~header:(Say.make ~ko:"요약" ~en:"Summary")
      ~priority:0 ~min_width:16 ~weight:4;
  ]

type measure =
  | Round_trip
  | Host_or_pool
  | Network
  | Shim_or_account
  | Failures

let has_failures_to_show metrics =
  Wire_infra.tool_metrics_need_notice metrics
  ||
  match metrics with
  | Wire_infra.Tools_measured { calls; _ } -> calls > 0
  | Wire_infra.Tools_unobserved _ -> false

let reported measure (sandbox : Wire_infra.keeper_sandbox_detail) =
  match measure, sandbox with
  | Round_trip, Wire_infra.Sandbox_ssh_keeper { pool; _ } -> (
      match pool.reachability with
      | Wire_infra.Ssh_reachable _ -> true
      | Wire_infra.Ssh_probe_pending | Wire_infra.Ssh_unreachable _ -> false)
  | Round_trip, (Sandbox_microvm _ | Sandbox_ssh_unbound _ | Sandbox_docker _) ->
      false
  | Host_or_pool, (Sandbox_microvm _ | Sandbox_ssh_keeper _) -> true
  | Host_or_pool, Sandbox_ssh_unbound { remote_endpoint; _ } ->
      Option.is_some remote_endpoint
  | Host_or_pool, Sandbox_docker _ -> false
  | Network, (Sandbox_microvm _ | Sandbox_docker _) -> true
  | Network, (Sandbox_ssh_keeper _ | Sandbox_ssh_unbound _) -> false
  | Shim_or_account, (Sandbox_microvm _ | Sandbox_ssh_keeper _) -> true
  | Shim_or_account, (Sandbox_ssh_unbound _ | Sandbox_docker _) -> false
  | ( Failures
    , (Sandbox_microvm _ | Sandbox_ssh_keeper _ | Sandbox_ssh_unbound _
      | Sandbox_docker _) ) ->
      has_failures_to_show (Sandbox_inspection.metrics sandbox)

let sandboxes rows =
  let reads =
    List.filter_map
      (function
        | Infra_store.Reported sandbox | Infra_store.Retained sandbox -> Some sandbox
        | Infra_store.Declared _ -> None)
      rows
  in
  let when_reported measure column =
    if List.exists (reported measure) reads then Some column else None
  in
  [
    Some
      (column "keeper" ~header:(Say.make ~ko:"Keeper" ~en:"Keeper")
         ~priority:0 ~min_width:12 ~weight:3);
    Some
      (column "backend" ~header:(Say.make ~ko:"백엔드" ~en:"Backend")
         ~priority:1 ~min_width:6 ~max_width:16 ~weight:1);
    Some
      (column "status" ~header:(Say.make ~ko:"상태" ~en:"State")
         ~priority:0 ~min_width:7 ~max_width:20 ~weight:1);
    when_reported Round_trip
      (column "rtt" ~header:(Say.make ~ko:"RTT" ~en:"RTT")
         ~priority:2 ~min_width:6 ~max_width:7 ~weight:1 ~align:Table.Right);
    when_reported Host_or_pool
      (column "host_pool" ~header:(Say.make ~ko:"호스트/풀" ~en:"Host/Pool")
         ~priority:1 ~min_width:10 ~max_width:20 ~weight:2);
    when_reported Network
      (column "network" ~header:(Say.make ~ko:"네트워크" ~en:"Net")
         ~priority:3 ~min_width:8 ~max_width:9 ~weight:1);
    when_reported Shim_or_account
      (column "shim_acct" ~header:(Say.make ~ko:"심/계정" ~en:"Shim/Acct")
         ~priority:2 ~min_width:9 ~max_width:13 ~weight:2);
    when_reported Failures
      (column "fail24" ~header:(Say.make ~ko:"24h 실패" ~en:"24h Fail")
         ~priority:1 ~min_width:8 ~max_width:9 ~weight:1 ~align:Table.Right);
  ]
  |> List.filter_map Fun.id

let sandboxes_col_gap (rect : Rect.t) = if rect.w >= 90 then 2 else 1
