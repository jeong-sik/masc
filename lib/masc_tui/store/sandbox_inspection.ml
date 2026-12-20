open Masc_tui_core
open Masc_tui_protocol
open Wire_infra

type section = Resources | Metrics | Events

type row =
  | Heading of section
  | Spacer
  | Guest of Wire_infra.microvm_guest
  | Socket of Wire_infra.socket_status
  | Shim of Wire_infra.shim_parity
  | Allocation of Wire_infra.microvm_guest
  | Volume of Wire_infra.volume_status
  | Pool of Wire_infra.ssh_pool
  | Account of Wire_infra.ssh_pool
  | Reachability of Wire_infra.ssh_reachability
  | Sessions of Wire_infra.ssh_pool
  | Dispatch of Yojson.Safe.t
  | Backend of string
  | Binding of string
  | Endpoint of string
  | Network of Wire_infra.sandbox_network_mode
  | Calls of Wire_infra.tool_measurement
  | Latency of Wire_infra.tool_measurement
  | Failures of Wire_infra.tool_measurement
  | Attributed_only_note
  | Metrics_unavailable of Wire_infra.tool_absence

type layout = {
  chart : (int * Wire_infra.tool_measurement) option;
  band_height : int;
  rows : row list;
  event_capacity : int;
}

let resources = function
  | Sandbox_microvm g ->
      [ Guest g; Socket g.agent_socket; Shim g.shim_parity
      ; Allocation g; Volume g.volume ]
  | Sandbox_ssh_keeper { pool; session } ->
      let dispatch =
        match session.last_dispatch with
        | (`Assoc (_ :: _) as record) -> [ Dispatch record ]
        | `Null | `Assoc [] | `List _ | `String _ | `Bool _
        | `Int _ | `Intlit _ | `Float _ -> []
      in
      Pool pool :: Account pool :: Reachability pool.reachability :: Sessions pool :: dispatch
  | Sandbox_ssh_unbound u ->
      Backend u.backend :: Binding (ssh_binding_name u.binding_state)
      :: Option.to_list (Option.map (fun ep -> Endpoint ep) u.remote_endpoint)
  | Sandbox_docker d -> [ Backend d.backend; Network d.network_mode ]

let metrics = function
  | Sandbox_microvm g -> g.metrics_24h
  | Sandbox_ssh_keeper { session; _ } -> session.metrics_24h
  | Sandbox_ssh_unbound u -> u.metrics_24h
  | Sandbox_docker d -> d.metrics_24h

let absence_label = function
  | Not_requested -> Say.make ~ko:"집계 미요청" ~en:"Not requested"
  | Read_failed -> Say.make ~ko:"기록 조회 실패" ~en:"Read failed"
  | Caller_omitted -> Say.make ~ko:"호출자 목록 누락" ~en:"Caller omitted"

let coverage_note =
  Say.make ~ko:"호출자를 확인한 기록만" ~en:"Attributed calls only"

let calls_label ~lang (m : tool_measurement) =
  let count n ko en = Printf.sprintf "%d %s" n (Say.resolve lang (Say.make ~ko ~en)) in
  let settled = m.calls - m.deferred in
  let deferred = count m.deferred "보류" "deferred" in
  match Wire_tool_series.failure_percent ~calls:m.calls ~failures:m.failures ~deferred:m.deferred with
  | None -> if m.calls = 0 then count 0 "호출" "calls" else deferred
  | Some percent ->
      let label = Say.resolve lang (Say.make ~ko:"실패" ~en:"failed") in
      let outcome = Printf.sprintf "%d/%d %s" m.failures settled label in
      let pending = if m.deferred = 0 then [] else [deferred] in
      String.concat " · " (outcome :: pending @ [Printf.sprintf "%.1f%%" percent])

let summary ~lang = function
  | Tools_unobserved why ->
      "24h · " ^ Say.resolve lang (absence_label why), Theme.Status_attention
  | Tools_measured m ->
      let scope = match m.coverage with
        | All_recorded -> ""
        | Attributed_only -> Say.resolve lang coverage_note ^ " · "
      in
      let tone =
        if m.failures > 0 then Theme.Status_attention
        else if m.calls = m.deferred then Theme.Status_historical
        else Theme.Status_ok
      in
      "24h · " ^ scope ^ calls_label ~lang m, tone

let layout ~zoomed ~height entry =
  let metric_rows, breakdown =
    match metrics entry with
    | Tools_unobserved why -> [Metrics_unavailable why], None
    | Tools_measured m ->
        let scope = match m.coverage with
          | All_recorded -> []
          | Attributed_only -> [Attributed_only_note]
        in
        let latency = if m.calls = 0 then [] else [Latency m] in
        let failures, chart =
          if m.failures = 0 then [], None else [Failures m], Some m
        in
        scope @ (Calls m :: latency) @ failures, chart
  in
  let sections =
    [ Heading Resources :: resources entry
    ; Heading Metrics :: metric_rows
    ; [ Heading Events ] ]
  in
  let required = List.fold_left (fun n rows -> n + List.length rows) 0 sections in
  (* The title band takes one line, two if its subtitle fits. Keep a line
     for events before allocating space to the chart or section gaps. *)
  let spare = height - required - 1 in
  let band_height = if spare >= 2 then 2 else 1 in
  let chart_lines = 3 in
  let chart =
    if zoomed && spare >= band_height + chart_lines then
      Option.map (fun m -> chart_lines, m) breakdown
    else None
  in
  let chart_height = Option.fold ~none:0 ~some:fst chart in
  let rows =
    if spare >= band_height + chart_height + List.length sections then
      List.concat_map (fun items -> Spacer :: items) sections
    else List.concat sections
  in
  { chart; band_height; rows;
    event_capacity = max 0 (height - chart_height - band_height - List.length rows) }

let network_mode = function
  | Net_inherit -> "inherit"
  | Net_none -> "none"
  | Net_policy -> "policy"

let opt_string = function None -> `Null | Some s -> `String s

let observed_int obs =
  match Observed.to_option obs with Some n -> `Int n | None -> `Null

let state name fields = `Assoc (("state", `String name) :: fields)

let socket = function
  | Socket_present { path_basename } ->
      state "present" [ "path_basename", opt_string path_basename ]
  | Socket_absent { path_basename } ->
      state "absent" [ "path_basename", opt_string path_basename ]
  | Socket_non_socket { file_kind } ->
      state "non_socket" [ "file_kind", opt_string file_kind ]
  | Socket_unreadable { detail } -> state "unreadable" [ "detail", opt_string detail ]

let shim = function
  | Shim_matched id -> state "matched" [ "identity", `String id ]
  | Shim_mismatch { shim_identity; server_identity } ->
      state "mismatch"
        [ "shim_identity", `String shim_identity; "server_identity", opt_string server_identity ]
  | Shim_undeclared -> state "undeclared" []
  | Shim_unavailable reason -> state "unavailable" [ "reason", `String reason ]

let volume = function
  | Volume_declared name -> state "declared" [ "name", `String name ]
  | Volume_invalid reason -> state "invalid" [ "reason", `String reason ]

let reachability = function
  | Ssh_probe_pending -> state "pending" []
  | Ssh_reachable { rtt_ms; measured_at_unix } ->
      state "reachable"
        [ "rtt_ms", `Float rtt_ms; "measured_at_unix", `Float measured_at_unix ]
  | Ssh_unreachable { detail; measured_at_unix } ->
      state "unreachable"
        [ "detail", `String detail; "measured_at_unix", `Float measured_at_unix ]

let attributes = function
  | Sandbox_microvm g ->
      [ "backend", `String g.backend
      ; "guest_name", `String g.guest_name
      ; "presence", `String (guest_presence_name g.presence)
      ; "socket", socket g.agent_socket
      ; "shim_parity", shim g.shim_parity
      ; "network_mode", `String (network_mode g.network_mode)
      ; "cpus", observed_int g.cpus
      ; "memory_mib", observed_int g.memory_mib
      ; "volume", volume g.volume ]
  | Sandbox_ssh_keeper { pool; session } ->
      [ "pool", `String pool.pool_name
      ; "host", `String pool.host
      ; "port", `Int pool.port
      ; "unix_user", `String pool.unix_user
      ; "remote_root", `String pool.remote_root
      ; "private_home", `Bool pool.private_home
      ; "active_sessions", observed_int pool.active_sessions
      ; "max_sessions", `Int pool.max_sessions
      ; "reachability", reachability pool.reachability
      ; "last_dispatch", session.last_dispatch ]
  | Sandbox_ssh_unbound u ->
      [ "backend", `String u.backend
      ; "binding_state", `String (ssh_binding_name u.binding_state)
      ; "remote_endpoint", opt_string u.remote_endpoint ]
  | Sandbox_docker d ->
      [ "backend", `String d.backend
      ; "network_mode", `String (network_mode d.network_mode) ]

let json_of_metrics = function
  | Tools_unobserved why ->
      let reason = match why with
        | Not_requested -> "not_requested"
        | Read_failed -> "read_failed"
        | Caller_omitted -> "caller_omitted"
      in
      state "unobserved" [ "reason", `String reason ]
  | Tools_measured m ->
      let coverage = match m.coverage with
        | All_recorded -> "all_recorded"
        | Attributed_only -> "attributed_only"
      in
      let opt_float obs =
        match Observed.to_option obs with Some f -> `Float f | None -> `Null
      in
      let fc = m.failure_classes in
      state "measured"
        [
          ("coverage", `String coverage);
          ("calls", `Int m.calls);
          ("deferred", `Int m.deferred);
          ("failures", `Int m.failures);
          ("failure_unclassified", `Int fc.unclassified);
          ("p50_ms", opt_float m.p50_ms);
          ("p95_ms", opt_float m.p95_ms);
          ("max_ms", opt_float m.max_ms);
          ( "failure_classes"
          , `Assoc
              [
                ("dependency_unavailable", `Int fc.dependency_unavailable);
                ("runtime_failure", `Int fc.runtime_failure);
                ("policy_rejection", `Int fc.policy_rejection);
                ("workflow_rejection", `Int fc.workflow_rejection);
                ("operator_cancelled", `Int fc.operator_cancelled);
              ] );
        ]

let json_lines detail =
  let json =
    `Assoc (("keeper", `String (sandbox_keeper detail))
            :: attributes detail @ [ "metrics_24h", json_of_metrics (metrics detail) ])
  in
  Masc_tui_ui.Json_tree.flatten ~max_depth:5 ~redact_secrets:true json


let retained ~keeper t =
  match Infra_store.observed_sandbox_row ~keeper t with
  | Some (Infra_store.Retained _) -> true
  | Some (Infra_store.Reported _ | Infra_store.Declared _) | None -> false

let notices ~keeper ~fallback t =
  let read = Infra_store.keeper_sandbox_read_for ~keeper t in
  let source =
    match fallback with
    | Some Infra_store.Fleet_snapshot ->
        if retained ~keeper t then
          [ Say.make ~ko:"이전 플릿 관측" ~en:"Previous fleet snapshot" ]
        else [ Say.make ~ko:"플릿 스냅샷" ~en:"Fleet snapshot" ]
    | Some Infra_store.Keeper_roster -> [ Say.make ~ko:"키퍼 목록 기반" ~en:"From Keeper roster" ]
    | None ->
        if Option.is_some (Infra_store.keeper_sandbox_detail read) then
          [ Say.make ~ko:"마지막 상세 관측" ~en:"Last detail observed" ]
        else []
  in
  let notice tone label details =
    let body =
      match source @ details with
      | [] -> []
      | items -> [ (Say.concat ~sep:" · " items, tone) ]
    in
    (label, tone) :: body
  in
  let retry label =
    Say.concat ~sep:" · " [ label; Say.make ~ko:"[r] 재시도" ~en:"[r] Retry" ]
  in
  match read.pending, read.observation with
    | Some _, _ | None, Observed.Loading _ ->
        notice Theme.Status_active
          (Say.make ~ko:"상세 조회 중…" ~en:"Reading detail…") []
    | None, Observed.Absent ->
        notice Theme.Status_historical
          (retry (Say.make ~ko:"상세 없음" ~en:"No detail")) []
    | None, Observed.Unreported ->
        notice Theme.Status_historical
          (Say.make ~ko:"상세 조회 전" ~en:"Detail awaits a read") []
    | None, Observed.Failed failure ->
        (match Observed.refusal_notice failure with
         | Some label -> notice Theme.Status_attention label []
         | None ->
             notice Theme.Status_critical
               (retry (Say.make ~ko:"상세 조회 실패" ~en:"Detail read failed"))
               [ Say.literal failure.reason ])
    | None, Observed.Value { freshness = Observed.Stale; reading; _ } ->
        let refusal =
          match reading with
          | Observed.Read_failed failure -> Observed.refusal_notice failure
          | Observed.Idle | Observed.Reading _ -> None
        in
        (match refusal with
         | Some label -> [ (label, Theme.Status_attention) ]
         | None ->
             [ (Say.make ~ko:"마지막 상세 관측" ~en:"Last detail observed", Theme.Status_historical) ])
    | None, Observed.Value { freshness = Observed.Fresh; _ } ->
        if retained ~keeper t then
          [ Say.make ~ko:"이전 관측" ~en:"Previous measurement", Theme.Status_historical ]
        else []
