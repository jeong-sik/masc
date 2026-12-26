open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

let connector_status_display ~lang = function
  | Wire_connectors.Connector_connected ->
      ( Glyph.Live_healthy
      , Theme.Status_ok
      , Say.resolve lang (Say.make ~ko:"연결됨" ~en:"Connected") )
  | Wire_connectors.Connector_connected_unavailable ->
      ( Glyph.Warning_triangle
      , Theme.Status_attention
      , Say.resolve lang (Say.make ~ko:"응답 불가" ~en:"Unavailable") )
  | Wire_connectors.Connector_disconnected ->
      ( Glyph.Live_idle
      , Theme.Status_historical
      , Say.resolve lang (Say.make ~ko:"연결 끊김" ~en:"Disconnected") )
  | Wire_connectors.Connector_offline ->
      ( Glyph.Live_failing
      , Theme.Status_critical
      , Say.resolve lang (Say.make ~ko:"오프라인" ~en:"Offline") )
  | Wire_connectors.Connector_stale ->
      ( Glyph.Transport_stale
      , Theme.Status_attention
      , Say.resolve lang (Say.make ~ko:"응답 지연" ~en:"Stale") )

let server_word ~lang = Say.resolve lang (Say.make ~ko:"서버" ~en:"server")

(* A channel shows its name when one has been seen, else its id; a server shows
   the word "server" and its id. *)
let bound_target_label ~lang ~rt ~connector_id
    (b : Wire_connectors.connector_binding) =
  match b.target with
  | Wire_connectors.Channel_target channel_id -> (
      match
        Runtime_connectors_store.connector_channel_name ~connector_id ~channel_id rt
      with
      | Some name -> "#" ^ name
      | None -> channel_id)
  | Wire_connectors.Server_target server_id ->
      Printf.sprintf "%s %s" (server_word ~lang) server_id

(* What the row does with messages that do not start a turn, then which
   messages start one. The first part is the short one, so a cell that clips the
   text still shows it. A row without a trigger of its own follows the
   connector's. *)
let binding_stance_label ~lang (stance : Wire_connectors.binding_stance) =
  let trigger =
    match stance.trigger with
    | Some trigger -> trigger
    | None -> Say.resolve lang (Say.make ~ko:"정책 따름" ~en:"inherit")
  in
  let unmentioned =
    match stance.unmentioned with
    | Wire_connectors.Unmentioned_wake ->
        Say.resolve lang (Say.make ~ko:"깨움" ~en:"wake")
    | Wire_connectors.Unmentioned_passive ->
        Say.resolve lang (Say.make ~ko:"기록" ~en:"passive")
    | Wire_connectors.Unmentioned_ignore ->
        Say.resolve lang (Say.make ~ko:"무시" ~en:"ignore")
  in
  Printf.sprintf "%s · %s" unmentioned trigger

let gateway_state_display ~lang = function
  | Wire_connectors.Gateway_connected ->
      (Theme.Status_ok, Say.resolve lang (Say.make ~ko:"연결됨" ~en:"connected"))
  | Wire_connectors.Gateway_disconnected ->
      ( Theme.Status_attention
      , Say.resolve lang (Say.make ~ko:"연결 끊김" ~en:"disconnected") )
  | Wire_connectors.Gateway_awaiting_hello ->
      ( Theme.Status_attention
      , Say.resolve lang (Say.make ~ko:"초기 연결 대기" ~en:"awaiting handshake") )
  | Wire_connectors.Gateway_identifying ->
      ( Theme.Status_attention
      , Say.resolve lang (Say.make ~ko:"인증 중" ~en:"identifying") )
  | Wire_connectors.Gateway_resuming ->
      ( Theme.Status_attention
      , Say.resolve lang (Say.make ~ko:"세션 이어받는 중" ~en:"resuming") )
  | Wire_connectors.Gateway_reconnect_pending ->
      ( Theme.Status_attention
      , Say.resolve lang (Say.make ~ko:"재연결 대기" ~en:"reconnect pending") )
  | Wire_connectors.Gateway_failed ->
      (Theme.Status_critical, Say.resolve lang (Say.make ~ko:"실패" ~en:"failed"))

let directory_state_display ~lang = function
  | Wire_connectors.Directory_not_started ->
      Say.resolve lang (Say.make ~ko:"아직 안 읽음" ~en:"not started")
  | Wire_connectors.Directory_refreshing ->
      Say.resolve lang (Say.make ~ko:"읽는 중" ~en:"refreshing")
  | Wire_connectors.Directory_complete ->
      Say.resolve lang (Say.make ~ko:"모두 읽음" ~en:"complete")
  | Wire_connectors.Directory_partial ->
      Say.resolve lang (Say.make ~ko:"일부만 읽음" ~en:"partial")

let socket_line ~lang ~(theme : Theme.t) (gateway : Wire_connectors.connector_gateway) =
  let ready =
    Option.value
      ~default:(Glyph.to_utf8 Glyph.Missing_absent)
      gateway.last_ready_at
  in
  let tone, state, detail =
    match gateway.config_state with
    | Wire_connectors.Config_disabled ->
        ( Theme.Status_historical
        , Say.resolve lang (Say.make ~ko:"꺼짐" ~en:"off")
        , Say.resolve lang (Say.make ~ko:"커넥터 꺼짐" ~en:"connector disabled") )
    | Wire_connectors.Config_invalid reason ->
        ( Theme.Status_critical
        , Say.resolve lang (Say.make ~ko:"설정 오류" ~en:"config error")
        , reason )
    | Wire_connectors.Config_enabled ->
        let state_tone, state =
          gateway_state_display ~lang gateway.gateway_state
        in
        (* Discord says whether its one bot token is set. Slack's sockets
           are the Keepers' own apps, each with its own token, so it names
           none ([None]); a Keeper app's fault stays in the connector error
           text. *)
        let token_tone, token =
          match gateway.bot_token_present with
          | Some false ->
              ( Some Theme.Status_critical
              , Say.make ~ko:"봇 토큰 없음" ~en:"no bot token" )
          | Some true -> (None, Say.make ~ko:"토큰 있음" ~en:"token set")
          | None ->
              (None, Say.make ~ko:"Keeper 앱마다 토큰" ~en:"a token per Keeper app")
        in
        ( Option.value token_tone ~default:state_tone
        , state
        , Say.resolve lang token )
  in
  ( Printf.sprintf "%s %s · %s · READY %s"
      (Say.resolve lang (Say.make ~ko:"게이트웨이" ~en:"Gateway"))
      state detail ready
  , H.status_style ~theme tone )

let directory_line ~lang ~(theme : Theme.t) (d : Wire_connectors.server_directory) =
  let failures =
    List.filter_map
      (fun (label, scopes) ->
        match scopes with
        | [] -> None
        | _ :: _ ->
            Some
              (Printf.sprintf "%s: %s" (Say.resolve lang label)
                 (String.concat ", " scopes)))
      [
        (Say.make ~ko:"권한 거절" ~en:"permission denied", d.permission_denied);
        (Say.make ~ko:"인증 실패" ~en:"auth failed", d.authentication_failed);
        (Say.make ~ko:"오류" ~en:"errors", d.directory_errors);
      ]
  in
  ( String.concat " · "
      (Printf.sprintf "%s %s"
         (Say.resolve lang (Say.make ~ko:"디렉터리" ~en:"Directory"))
         (directory_state_display ~lang d.directory_state)
      :: failures)
  , match failures with
    | [] -> H.secondary_style ~theme ()
    | _ :: _ -> H.status_style ~theme Theme.Status_attention )

let trigger_words ~lang policy =
  Printf.sprintf "%s %s"
    (Say.resolve lang (Say.make ~ko:"트리거" ~en:"Trigger"))
    policy

let bot_words ~lang (d : Wire_connectors.server_directory) =
  let bot =
    match d.bot_user_name with
    | Some name -> "@" ^ name
    | None -> Glyph.to_utf8 Glyph.Missing_absent
  in
  Printf.sprintf "%s %s · %s %d"
    (Say.resolve lang (Say.make ~ko:"봇" ~en:"Bot"))
    bot
    (Say.resolve lang (Say.make ~ko:"서버" ~en:"Servers"))
    d.guild_count

let gateway_line ~lang ~theme : Runtime_connectors_store.gateway_line -> string * Style.t =
  function
  | Socket gateway -> socket_line ~lang ~theme gateway
  | Trigger policy -> (trigger_words ~lang policy, H.secondary_style ~theme ())
  | Directory directory -> directory_line ~lang ~theme directory
  | Bot_and_trigger (directory, policy) ->
      ( bot_words ~lang directory ^ " · " ^ trigger_words ~lang policy
      , H.secondary_style ~theme () )

let draw_line ~grid (row : Rect.t) (text, style) =
  ignore
    (H.put_clipped ~grid ~clip:row ~x:row.x ~y:row.y ~max_w:row.w ~style text)

let draw_gateway ~lang ~theme ~grid (rect : Rect.t) connector =
  Runtime_connectors_store.gateway_lines connector
  |> List.take rect.h
  |> List.iteri (fun i line ->
         draw_line ~grid
           { rect with y = rect.y + i; h = 1 }
           (gateway_line ~lang ~theme line))

let stance_words ~lang (b : Wire_connectors.connector_binding) =
  match b.stance with
  | Some stance -> binding_stance_label ~lang stance
  | None -> Glyph.to_utf8 Glyph.Missing_absent

(* A half-width table clips a Discord id and a [user_only:<id>] trigger, so the
   selected row's full id and stance are written on their own lines under it. *)
let draw_selected_binding ~lang ~theme ~grid (card : Runtime_panes.bindings)
    (b : Wire_connectors.connector_binding) =
  let kind =
    match b.target with
    | Wire_connectors.Channel_target _ ->
        Say.resolve lang (Say.make ~ko:"채널" ~en:"channel")
    | Wire_connectors.Server_target _ -> server_word ~lang
  in
  let style = H.secondary_style ~theme () in
  draw_line ~grid card.id
    ( Printf.sprintf "%s ID %s" kind (Wire_connectors.binding_target_id b.target)
    , style );
  draw_line ~grid card.stance
    ( Printf.sprintf "%s %s"
        (Say.resolve lang (Say.make ~ko:"반응" ~en:"Stance"))
        (stance_words ~lang b)
    , style )

let draw_connector_bindings ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp ~focused grid =
  let lang = model.lang in
  let rt = model.runtime in
  let selected = Runtime_connectors_store.selected_connector rt in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec
         ?subtitle:
           (Option.map
              (fun (c : Wire_connectors.connector_row) -> c.display_name)
              selected)
         ~focused
         ~hotkey:
           (Say.resolve lang (Say.make ~ko:"[U] 해제" ~en:"[U] Unbind"))
         (Say.resolve lang
            (Say.make ~ko:"바인딩" ~en:"Bindings")))
  in
  if not (Rect.is_empty inner) then
    match selected with
    | None -> ()
    | Some c -> (
        let card = Runtime_panes.connector_bindings inner c in
        draw_gateway ~lang ~theme ~grid card.gateway c;
        match c.configured_bindings with
        | None ->
            H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp card.body) ~theme
              ~hint:
                (Say.resolve lang
                   (Say.make ~ko:"Keeper마다 자체 앱으로 수신합니다"
                      ~en:"Each Keeper answers through its own app"))
              (Say.resolve lang
                 (Say.make ~ko:"바인딩을 두지 않는 커넥터"
                    ~en:"This connector keeps no bindings"))
        | Some (Wire_connectors.Bindings_unreadable reason) ->
            H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp card.body) ~theme
              ~hint:reason
              (Say.resolve lang
                 (Say.make ~ko:"바인딩 저장소를 읽지 못함"
                    ~en:"Binding store unreadable"))
        | Some (Wire_connectors.Bindings_read []) ->
            H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp card.body) ~theme
              ~hint:
                (Say.resolve lang
                   (Say.make ~ko:"[n] 키로 채널을 연결하세요"
                      ~en:"Press [n] to bind a channel"))
              (Say.resolve lang
                 (Say.make ~ko:"바인딩 없음" ~en:"No bound channels"))
        | Some (Wire_connectors.Bindings_read bindings) ->
            let rows =
              List.map
                (fun (b : Wire_connectors.connector_binding) ->
                  let name, row_id =
                    match b.target with
                    | Wire_connectors.Channel_target channel_id ->
                        ( (match
                             Runtime_connectors_store.connector_channel_name
                               ~connector_id:c.connector_id ~channel_id rt
                           with
                          | Some name -> "#" ^ name
                          | None -> Glyph.to_utf8 Glyph.Missing_unreported)
                        , "channel:" ^ channel_id )
                    | Wire_connectors.Server_target server_id ->
                        (server_word ~lang, "server:" ^ server_id)
                  in
                  {
                    Table.id = row_id;
                    cells =
                      [
                        ("name", Table.text_cell name);
                        ( "id"
                        , Table.text_cell
                            ~fg:(Color.of_rgb theme.text_secondary)
                            (Wire_connectors.binding_target_id b.target) );
                        ("keeper", Table.text_cell ("@" ^ b.keeper_name));
                        ( "stance"
                        , Table.text_cell
                            ~fg:(Color.of_rgb theme.text_secondary)
                            (stance_words ~lang b) );
                      ];
                  })
                bindings
            in
            let selected_index =
              Text_util.clamp_index (List.length bindings)
                rt.connector_binding_selected_index
            in
            Option.iter
              (draw_selected_binding ~lang ~theme ~grid card)
              (List.nth_opt bindings selected_index);
            ignore
              (Table.draw grid ~rect:card.body ~theme ~caps:H.default_caps
                 ~lang
                 ~col_gap:(Layout.table_col_gap bp)
                 ~scroll:rt.connector_binding_scroll_offset
                 ~selected:selected_index ~focused
                 ~columns:Runtime_table_columns.connector_bindings rows))

let render ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let rt = model.runtime in
  let panes = Runtime_panes.connectors ~bp rect model in
  let sel_conn_names_sub =
    match Runtime_connectors_store.selected_connector rt with
    | Some c -> (
        match
          Runtime_connectors_store.connector_channel_names ~connector_id:c.connector_id rt
        with
        | [] -> None
        | ns ->
            let preview =
              ns |> List.take 3
              |> List.map (fun (m : Wire_connectors.connector_name_mapping) ->
                     "#" ^ m.name)
              |> String.concat ", "
            in
            Some
              (Printf.sprintf "%d named: %s" (List.length ns) preview))
    | None -> None
  in
  let list_focused = Pane_focus.pane_focused model 0 in
  let bindings_focused = Pane_focus.detail_pane_focused ~detail_index:1 model in
  if not (Rect.is_empty panes.bindings) then
    draw_connector_bindings ~model ~cache ~rect:panes.bindings ~theme ~bp
      ~focused:bindings_focused grid;
  let left_inner =
    if Rect.is_empty panes.list then Rect.empty
    else
      Card.draw ~cache grid ~rect:panes.list ~theme
        (H.card_spec ?subtitle:sel_conn_names_sub ~focused:list_focused
           ~hotkey:
             (Say.resolve lang
                (Say.make
                   ~ko:"[n] 바인드 · [e] 설정"
                   ~en:"[n] Bind · [e] Config"))
           (Say.resolve lang
              (Say.make ~ko:"채널 게이트 커넥터" ~en:"Channel Gate Connectors")))
  in
  if not (Rect.is_empty left_inner) then begin
    let cs = Runtime_connectors_store.filtered_connectors rt in
    match rt.connectors with
    | Observed.Value _ when cs <> [] ->
        let rows =
          List.map
            (fun (c : Wire_connectors.connector_row) ->
              let g, tone, st = connector_status_display ~lang c.connection in
              let ch, bind_count =
                match c.configured_bindings with
                | None ->
                    let not_kept = Glyph.to_utf8 Glyph.Missing_absent in
                    (not_kept, not_kept)
                | Some (Wire_connectors.Bindings_unreadable _) ->
                    let unread = Glyph.to_utf8 Glyph.Missing_unreported in
                    (unread, unread)
                | Some (Wire_connectors.Bindings_read []) ->
                    (Glyph.to_utf8 Glyph.Missing_absent, "0")
                | Some (Wire_connectors.Bindings_read (first :: rest)) ->
                    let label =
                      bound_target_label ~lang ~rt ~connector_id:c.connector_id
                        first
                    in
                    ( (match rest with
                       | [] -> label
                       | _ :: _ ->
                           Printf.sprintf "%s (+%d)" label (List.length rest))
                    , Int.to_string (1 + List.length rest) )
              in
              let detail =
                let disabled_label =
                  Say.resolve lang (Say.make ~ko:"꺼짐" ~en:"disabled")
                in
                match c.config_state, c.error with
                | Wire_connectors.Config_disabled, None -> Some disabled_label
                | Wire_connectors.Config_disabled, Some e ->
                    Some (Printf.sprintf "%s · %s" disabled_label e)
                | Wire_connectors.Config_invalid reason, None -> Some reason
                | Wire_connectors.Config_invalid reason, Some e
                  when String.equal reason e ->
                    Some reason
                | Wire_connectors.Config_invalid reason, Some e ->
                    Some (Printf.sprintf "%s · %s" reason e)
                | Wire_connectors.Config_enabled, Some e -> Some e
                | Wire_connectors.Config_enabled, None ->
                    if c.enabled then None else Some disabled_label
              in
              let name_s =
                match detail with
                | Some d -> Printf.sprintf "%s (%s)" c.display_name d
                | None -> c.display_name
              in
              {
                Table.id = c.connector_id;
                cells =
                  [
                    ("st", Table.Badge { glyph = Some g; text = st; tone });
                    ("name", Table.text_cell name_s);
                    ( "ch"
                    , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary) ch );
                    ("bind", Table.text_cell bind_count);
                  ];
              })
            cs
        in
        let sel = Text_util.clamp_index (List.length cs) rt.connector_selected_index in
        ignore
          (Table.draw grid ~rect:left_inner ~theme ~caps:H.default_caps ~lang
             ~col_gap:(Layout.table_col_gap bp)
             ~scroll:rt.connector_scroll_offset ~selected:sel
             ~focused:list_focused
             ~columns:Runtime_table_columns.connectors rows)
    | Observed.Value _ ->
        H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp left_inner) ~theme
          ~hint:
            (Say.resolve lang
               (Say.make ~ko:"[n] 키로 새 채널 커넥터를 연결하세요"
                  ~en:"Press [n] to bind a channel connector"))
          (Say.resolve lang
             (Say.make ~ko:"등록된 채널 커넥터 없음" ~en:"No channel connectors"))
    | ( Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) as obs ->
        H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp left_inner)
          ~theme ~lang obs
  end;
  let read_failures = Runtime_mcp_store.mcp_client_read_failures rt in
  let mcp_badge =
    match read_failures with
    | [] ->
        H.make_badge ~glyph:Glyph.Live_idle ~tone:Theme.Status_historical
          "SNAPSHOT · [r]"
    | failures ->
        H.make_badge ~glyph:Glyph.Warning_triangle ~tone:Theme.Status_attention
          (Say.resolve lang
             (Say.make
                ~ko:(Printf.sprintf "일부 실패 %d · [r]" (List.length failures))
                ~en:(Printf.sprintf "PARTIAL %d · [r]" (List.length failures))))
  in
  let right_inner =
    Card.draw ~cache grid ~rect:panes.detail ~theme
      (H.card_spec
         ~badge:mcp_badge
         ~focused:(Pane_focus.pane_focused model 2)
         (Say.resolve lang
            (Say.make ~ko:"MCP 클라이언트 · 브라우저 레인"
               ~en:"MCP Clients & Browser Lane")))
  in
  if not (Rect.is_empty right_inner) then begin
    let mcp_rect, summary = Runtime_panes.mcp_clients right_inner in
    let clients = Runtime_mcp_store.filtered_mcp_clients rt in
    (match rt.mcp_clients with
     | Observed.Value _ when clients <> [] ->
         let rows =
           List.map
             (fun (cl : Wire_mcp_clients.mcp_client_row) ->
               let kp =
                 match cl.keeper_name with
                 | Some k -> "@" ^ k
                 | None -> Glyph.to_utf8 Glyph.Missing_absent
               in
               {
                 Table.id = cl.name;
                 cells =
                   [
                     ("name", Table.text_cell cl.name);
                     ( "type"
                     , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                         cl.agent_type );
                     ( "st"
                     , Table.Badge
                         {
                           glyph = Some Glyph.Live_healthy;
                           text = cl.status;
                           tone = Theme.Status_ok;
                         } );
                     ("keeper", Table.text_cell kp);
                     ( "caps"
                     , Table.text_cell
                         (Int.to_string (List.length cl.capabilities)) );
                   ];
               })
             clients
         in
         let sel =
           Text_util.clamp_index (List.length clients) rt.mcp_client_selected_index
         in
         ignore
           (Table.draw grid ~rect:mcp_rect ~theme ~caps:H.default_caps ~lang
              ~col_gap:(Layout.table_col_gap bp)
              ~scroll:rt.mcp_client_scroll_offset ~selected:sel
              ~focused:(Pane_focus.pane_focused model 2)
              ~columns:Runtime_table_columns.mcp_clients rows)
     | Observed.Value { data = (snap : Wire_mcp_clients.mcp_clients_snapshot); _ } -> (
         match snap.clients, snap.read_failures with
         | _ :: _, failures ->
             let hint =
               match failures with
               | [] -> None
               | _ :: _ -> Some (String.concat " · " failures)
             in
             H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp mcp_rect) ~theme
               ?hint
               (Say.resolve lang
                  (Say.make ~ko:"필터와 일치하는 MCP 클라이언트 없음"
                     ~en:"No MCP clients match the filter"))
         | [], [] ->
             H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp mcp_rect) ~theme
               (Say.resolve lang
                  (Say.make ~ko:"연결된 MCP 클라이언트 없음"
                     ~en:"No connected MCP clients"))
         | [], (_ :: _ as failures) ->
             H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp mcp_rect) ~theme
               ~hint:(String.concat " · " failures)
               (Say.resolve lang
                  (Say.make ~ko:"일부 MCP 클라이언트 출처를 읽지 못했습니다"
                     ~en:"Some MCP client sources could not be read")))
     | ( Observed.Loading _
       | Observed.Absent
       | Observed.Unreported
       | Observed.Failed _ ) as obs ->
         H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp mcp_rect)
           ~theme ~lang obs);
    if not (Rect.is_empty summary) then begin
      let sum_r = H.pad_content ~bp summary in
      let y = ref sum_r.y and bot = Rect.bottom sum_r in
      if !y < bot then begin
        H.draw_divider ~grid ~rect:sum_r ~y:!y ~theme
          ~label:
            (Say.resolve lang
               (Say.make ~ko:"브라우저 · Add-on 요약"
                  ~en:"Browser & Add-ons Summary"))
          ();
        incr y
      end;
      (match Observed.to_option rt.browser_lane with
       | Some bl when !y < bot ->
           let g, tone =
             if bl.ok && bl.available then (Glyph.Live_healthy, Theme.Status_ok)
             else if bl.available then
               (Glyph.Warning_triangle, Theme.Status_attention)
             else (Glyph.Live_idle, Theme.Status_historical)
           in
           let line =
             Printf.sprintf "%s Browser avail=%b · clients=%d · issues=%d · auto=%b"
               (Glyph.to_utf8 g) bl.available bl.client_count bl.issue_count
               bl.automatic_browse_ok
           in
           ignore
             (H.put_clipped ~grid ~clip:sum_r ~x:sum_r.x ~y:!y ~max_w:sum_r.w
                ~style:(H.status_style ~theme tone) line);
           incr y
       | Some _ | None -> ());
      (match Observed.to_option rt.lane_addons with
       | Some la when !y < bot ->
           let live_n =
             List.fold_left
               (fun acc (i : Wire_lane_addons.addon_instance) ->
                 match i.runtime_presence with
                 | Wire_lane_addons.Addon_live -> acc + 1
                 | Wire_lane_addons.Addon_retained -> acc)
               0 la.instances
           in
           ignore
             (H.put_clipped ~grid ~clip:sum_r ~x:sum_r.x ~y:!y ~max_w:sum_r.w
                ~style:(H.secondary_style ~theme ())
                (Printf.sprintf "Add-ons: %d live / %d total · [→] %s" live_n
                   (List.length la.instances)
                   (Say.resolve lang
                      (Say.make ~ko:"Add-on · 브라우저" ~en:"Add-ons & Browser"))))
       | Some _ | None -> ())
    end
  end
