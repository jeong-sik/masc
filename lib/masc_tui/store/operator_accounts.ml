open Masc_tui_core
open Masc_tui_protocol

let readable (m : Model.t) =
  Rbac_policy.can_fetch_get m.auth_session Cmd.Get_runtime_accounts

let accounts (m : Model.t) =
  if not (readable m) then []
  else
    match Observed.to_option m.runtime.usage_windows with
    | Some (uw : Wire_runtime.provider_usage_windows) -> uw.accounts
    | None -> []

let visible_rows (m : Model.t) =
  let own =
    List.map
      (fun (acc : Wire_account.provider_account) ->
        Account_store.Own_account acc.provider_account_id)
      (Account_store.accounts_list m.account)
  in
  let operator =
    List.map
      (fun (acct : Wire_runtime.account_usage) ->
        Account_store.Operator_account acct.scope_id)
      (accounts m)
  in
  own @ operator

let selected (m : Model.t) =
  match Account_store.selected_row ~rows:(visible_rows m) m.account with
  | Some (Account_store.Operator_account scope_id) ->
      List.find_opt
        (fun (acct : Wire_runtime.account_usage) ->
          String.equal acct.scope_id scope_id)
        (accounts m)
  | Some (Account_store.Own_account _) | None -> None

type key_target =
  | Key_for_provider of string
  | Key_by_login
  | Key_without_provider

let key_target (acct : Wire_runtime.account_usage) =
  match acct.credential_source with
  | Wire_runtime.Source_official_client_home _ -> Key_by_login
  | Wire_runtime.Source_env _ | Wire_runtime.Source_file _
  | Wire_runtime.Source_provider_row _ -> (
      match acct.providers with
      | (provider : Wire_runtime.usage_provider_ref) :: _ ->
          Key_for_provider provider.id
      | [] -> Key_without_provider)

let shares_runtime (acct : Wire_runtime.account_usage) runtime_ids =
  List.exists (fun id -> List.mem id acct.runtime_ids) runtime_ids

type login_target =
  | Login_integration of string
  | Login_by_key
  | Login_inventory_not_loaded
  | Login_without_integration

let login_target ~(inventory : Wire_runtime.setup_inventory option)
    (acct : Wire_runtime.account_usage) =
  match acct.credential_source with
  | Wire_runtime.Source_env _ | Wire_runtime.Source_file _
  | Wire_runtime.Source_provider_row _ ->
      Login_by_key
  | Wire_runtime.Source_official_client_home _ -> (
      match inventory with
      | None -> Login_inventory_not_loaded
      | Some inventory -> (
          match
            List.find_opt
              (fun (it : Wire_runtime.setup_integration) ->
                it.host_login = SIGN_IN && shares_runtime acct it.configured_runtime_ids)
              inventory.integrations
          with
          | Some it -> Login_integration it.id
          | None -> Login_without_integration))

type removal_target =
  | Remove_provider of string
  | Remove_by_key
  | Remove_shared_login of string list
  | Remove_without_provider

let removal_target (acct : Wire_runtime.account_usage) =
  match acct.credential_source with
  | Wire_runtime.Source_env _ | Wire_runtime.Source_file _
  | Wire_runtime.Source_provider_row _ ->
      Remove_by_key
  | Wire_runtime.Source_official_client_home _ -> (
      match acct.providers with
      | [ (provider : Wire_runtime.usage_provider_ref) ] -> Remove_provider provider.id
      | [] -> Remove_without_provider
      | _ :: _ :: _ as providers ->
          Remove_shared_login
            (List.map (fun (p : Wire_runtime.usage_provider_ref) -> p.id) providers))

let removal_of (m : Model.t) (acct : Wire_runtime.account_usage) =
  match m.account.operator_removal with
  | Some { Account_store.removal_scope_id; removal_phase }
    when String.equal removal_scope_id acct.scope_id ->
      Some removal_phase
  | Some _ | None -> None

let keepers_of ~(keepers : Wire_fleet.keeper_summary list)
    ~(lanes : Wire_runtime.failover_lane list) (acct : Wire_runtime.account_usage)
    =
  let reaches (k : Wire_fleet.keeper_summary) =
    List.mem k.runtime_id acct.runtime_ids
    || List.exists
         (fun (lane : Wire_runtime.failover_lane) ->
           String.equal lane.id k.runtime_id
           && shares_runtime acct lane.runtime_ids)
         lanes
  in
  keepers
  |> List.filter reaches
  |> List.map (fun (k : Wire_fleet.keeper_summary) -> k.name)
  |> List.sort_uniq String.compare

let logins_of ~(inventory : Wire_runtime.setup_inventory)
    (acct : Wire_runtime.account_usage) =
  let integration_ids =
    List.filter_map
      (fun (it : Wire_runtime.setup_integration) ->
        if shares_runtime acct it.configured_runtime_ids then Some it.id
        else None)
      inventory.integrations
  in
  List.filter_map
    (fun (e : Wire_runtime.setup_account_email) ->
      if List.mem e.integration_id integration_ids then Some e.account
      else None)
    inventory.account_emails

type tone =
  | Tone_header
  | Tone_row
  | Tone_selected_row
  | Tone_detail
  | Tone_muted
  | Tone_warning

type line = {
  text : string;
  tone : tone;
}

let say (m : Model.t) ~ko ~en = Say.resolve m.lang (Say.make ~ko ~en)
let clean text = Text_util.sanitize_single_line text

let provider_names (acct : Wire_runtime.account_usage) =
  match acct.providers with
  | [] -> clean acct.scope_id
  | providers ->
      providers
      |> List.map (fun (p : Wire_runtime.usage_provider_ref) ->
             clean p.display_name)
      |> String.concat ", "

let credential_state_text m = function
  | Wire_runtime.Credential_configured -> say m ~ko:"키 있음" ~en:"key set"
  | Wire_runtime.Credential_not_required ->
      say m ~ko:"키 필요 없음" ~en:"no key needed"
  | Wire_runtime.Credential_client_managed ->
      say m ~ko:"클라이언트 로그인" ~en:"client login"
  | Wire_runtime.Credential_person_scoped ->
      say m ~ko:"사람 계정" ~en:"person scoped"
  | Wire_runtime.Credential_missing -> say m ~ko:"키 없음" ~en:"key missing"
  | Wire_runtime.Credential_unconfigured ->
      say m ~ko:"설정 안 됨" ~en:"not configured"

let credential_is_broken = function
  | Some (Wire_runtime.Credential_missing | Wire_runtime.Credential_unconfigured)
    ->
      true
  | Some
      ( Wire_runtime.Credential_configured | Wire_runtime.Credential_not_required
      | Wire_runtime.Credential_client_managed
      | Wire_runtime.Credential_person_scoped )
  | None ->
      false

let window_short (m : Model.t) (w : Wire_runtime.usage_window) =
  let label = Usage_window_text.compact_label w.kind in
  if Runtime_store.meter_awaits_observation ~now_unix:m.freshness.last_wall_unix w then
    label ^ say m ~ko:" 관측 대기" ~en:" awaiting update"
  else match Usage_window_text.used_pct w with
  | Some pct -> label ^ " " ^ Usage_window_text.format_used_pct pct
  | None -> label

let usage_summary m (acct : Wire_runtime.account_usage) =
  match acct.state with
  | Wire_runtime.Account_not_reported_since_start ->
      say m ~ko:"사용량 보고 없음" ~en:"no usage reported"
  | Wire_runtime.Account_reported_no_windows _ ->
      say m ~ko:"한도 창 없음" ~en:"no windows"
  | Wire_runtime.Account_reported [] -> say m ~ko:"한도 창 없음" ~en:"no windows"
  | Wire_runtime.Account_reported windows ->
      windows |> List.map (window_short m) |> String.concat " · "

let row_text m (acct : Wire_runtime.account_usage) =
  let credential =
    match acct.credential_state with
    | Some state -> [ credential_state_text m state ]
    | None -> []
  in
  String.concat " · "
    ([ provider_names acct;
       clean (Wire_runtime.credential_source_line acct.credential_source) ]
    @ credential
    @ [ usage_summary m acct ])

let window_detail m ~now_unix (w : Wire_runtime.usage_window) =
  let reset =
    match w.resets_at_unix with
    | Some ts when Float.is_finite ts && ts > now_unix ->
        say m
          ~ko:(" · 리셋까지 " ^ Format_val.format_duration_s (ts -. now_unix))
          ~en:(" · resets in " ^ Format_val.format_duration_s (ts -. now_unix))
    | Some _ | None -> ""
  in
  "  " ^ window_short m w ^ reset

let names_or ~empty names =
  match names with [] -> empty | names -> String.concat ", " names

let removal_change_line m = function
  | Wire_runtime.Removal_table path ->
      say m ~ko:("표 삭제: [" ^ clean path ^ "]") ~en:("Remove table [" ^ clean path ^ "]")
  | Wire_runtime.Removal_lane_candidate { lane; runtime } ->
      say m
        ~ko:(Printf.sprintf "lane %s 후보에서 %s 빼기" (clean lane) (clean runtime))
        ~en:(Printf.sprintf "Drop %s from lane %s" (clean runtime) (clean lane))
  | Wire_runtime.Removal_exact_lane_slot { lane; runtime } ->
      say m
        ~ko:(Printf.sprintf "exact lane %s 칸에서 %s 빼기" (clean lane) (clean runtime))
        ~en:(Printf.sprintf "Drop %s from exact lane %s" (clean runtime) (clean lane))
  | Wire_runtime.Removal_media_override { key; runtime } ->
      say m
        ~ko:(Printf.sprintf "media %s 에서 %s 지우기" (clean key) (clean runtime))
        ~en:(Printf.sprintf "Clear %s from media %s" (clean runtime) (clean key))
  | Wire_runtime.Removal_assignment { keeper; runtime } ->
      say m
        ~ko:(Printf.sprintf "Keeper %s 의 %s 배정 풀기(기본 경로로)" (clean keeper) (clean runtime))
        ~en:(Printf.sprintf "Unassign %s from Keeper %s (default route)" (clean runtime) (clean keeper))

let removal_lines m (acct : Wire_runtime.account_usage) =
  let line tone text = { text; tone } in
  let preview_lines ~removing (preview : Wire_runtime.account_removal_preview) =
    match preview.removal_state with
    | Wire_runtime.Removal_refused reason ->
        [ line Tone_warning
            (say m ~ko:"지울 수 없음: " ~en:"Cannot remove: " ^ clean reason) ]
    | Wire_runtime.Removal_removable { changes; login_store } ->
        [ line Tone_warning
            (say m ~ko:"지우면 runtime.toml 이 이렇게 바뀝니다:"
               ~en:"Removing it changes runtime.toml:") ]
        @ List.map (fun change -> line Tone_detail ("  " ^ removal_change_line m change)) changes
        @ (match login_store with
          | Some path ->
              [ line Tone_detail
                  (say m ~ko:"  로그인 저장소는 디스크에 남음: "
                     ~en:"  The login store stays on disk: "
                  ^ clean path) ]
          | None -> [])
        @ [ (if removing then
               line Tone_muted (say m ~ko:"지우는 중" ~en:"removing...")
             else
               line Tone_warning
                 (say m ~ko:"[d] 한 번 더 누르면 지웁니다 · [Esc] 취소"
                    ~en:"[d] again removes it · [Esc] cancel")) ]
  in
  match removal_of m acct with
  | None -> []
  | Some Account_store.Removal_reading ->
      [ line Tone_muted
          (say m ~ko:"삭제 미리 보기 읽는 중" ~en:"reading what removal changes...") ]
  | Some (Account_store.Removal_read preview) -> preview_lines ~removing:false preview
  | Some (Account_store.Removal_removing preview) -> preview_lines ~removing:true preview

let detail_lines (m : Model.t) (acct : Wire_runtime.account_usage) =
  let now_unix = m.freshness.last_wall_unix in
  let detail text = { text; tone = Tone_detail } in
  let keepers =
    match
      ( Observed.to_option m.fleet.keepers,
        Observed.to_option m.runtime.runtime_resolved )
    with
    | Some keepers, Some (resolved : Wire_runtime.runtime_resolved_snapshot) ->
        names_or
          ~empty:(say m ~ko:"없음" ~en:"none")
          (keepers_of ~keepers ~lanes:resolved.lanes acct)
    | None, (Some _ | None) | Some _, None ->
        say m ~ko:"불러오지 않음" ~en:"not loaded"
  in
  let logins =
    match Observed.to_option m.runtime.setup_inventory with
    | None -> [ say m ~ko:"불러오지 않음" ~en:"not loaded" ]
    | Some inventory ->
        List.map
          (fun state -> clean (Wire_runtime.setup_account_line state))
          (logins_of ~inventory acct)
  in
  let credential =
    match acct.credential_state with
    | Some state -> credential_state_text m state
    | None -> say m ~ko:"보고 없음" ~en:"not reported"
  in
  let windows =
    match acct.state with
    | Wire_runtime.Account_reported (_ :: _ as windows) ->
        List.map (fun w -> detail (window_detail m ~now_unix w)) windows
    | Wire_runtime.Account_reported []
    | Wire_runtime.Account_reported_no_windows _
    | Wire_runtime.Account_not_reported_since_start ->
        [ detail ("  " ^ usage_summary m acct) ]
  in
  [ { text = provider_names acct ^ say m ~ko:"  [Esc] 목록" ~en:"  [Esc] list";
      tone = Tone_selected_row } ]
  @ removal_lines m acct
  @ [
    detail
      (say m ~ko:"출처: " ~en:"Source: "
      ^ clean (Wire_runtime.credential_source_line acct.credential_source));
    { text = say m ~ko:"키: " ~en:"Credential: " ^ credential;
      tone =
        (if credential_is_broken acct.credential_state then Tone_warning
         else Tone_detail) };
    detail
      (say m ~ko:"Runtime: " ~en:"Runtimes: "
      ^ names_or ~empty:(say m ~ko:"없음" ~en:"none")
          (List.map clean acct.runtime_ids));
    detail (say m ~ko:"Keeper: " ~en:"Keepers: " ^ keepers) ]
  @ List.map
      (fun text -> detail (say m ~ko:"로그인: " ~en:"Login: " ^ text))
      logins
  @ [ detail (say m ~ko:"한도:" ~en:"Windows:") ]
  @ windows

let detail_account (m : Model.t) =
  Option.bind (Account_store.operator_detail ~rows:(visible_rows m) m.account) (fun scope_id ->
      List.find_opt
        (fun (acct : Wire_runtime.account_usage) -> String.equal acct.scope_id scope_id)
        (accounts m))

let detail_open m = Option.is_some (detail_account m)

let move ~delta (m : Model.t) =
  match detail_account m with
  | None -> Account_store.move_selection ~rows:(visible_rows m) ~delta m.account
  | Some acct ->
      let last = Int.max 0 (List.length (detail_lines m acct) - 2) in
      let scroll_offset = Int.min last (Int.max 0 (m.account.scroll_offset + delta)) in
      { m.account with scroll_offset }

let section_lines (m : Model.t) =
  if not (readable m) then []
  else
    let header =
      { text = say m ~ko:"운영자 계정" ~en:"Operator accounts"; tone = Tone_header }
    in
    let status text tone = [ header; { text; tone } ] in
    match m.runtime.usage_windows with
    | Observed.Loading _ -> status (say m ~ko:"불러오는 중" ~en:"loading...") Tone_muted
    | Observed.Failed { reason; _ } -> status (clean reason) Tone_warning
    | Observed.Unreported | Observed.Absent ->
        status
          (say m ~ko:"불러오지 않음 ([r] 새로고침)" ~en:"not loaded ([r] refresh)")
          Tone_muted
    | Observed.Value { data = { Wire_runtime.accounts = []; _ }; _ } ->
        status (say m ~ko:"보고된 계정 없음" ~en:"none reported") Tone_muted
    | Observed.Value { data = { Wire_runtime.accounts; _ }; _ } -> (
        match detail_account m with
        | Some acct -> header :: detail_lines m acct
        | None ->
            let selected = Account_store.selected_row ~rows:(visible_rows m) m.account in
            header
            :: List.map
                 (fun (acct : Wire_runtime.account_usage) ->
                   let is_selected =
                     match selected with
                     | Some row ->
                         Account_store.equal_account_row row
                           (Account_store.Operator_account acct.scope_id)
                     | None -> false
                   in
                   {
                     text = row_text m acct;
                     tone = (if is_selected then Tone_selected_row else Tone_row);
                   })
                 accounts)

let viewport_lines ~height (m : Model.t) lines =
  if height <= 0 then []
  else
    match lines with
    | [] -> []
    | header :: title :: details when detail_open m ->
        let pinned = if height >= 3 then [ header; title ] else if height = 2 then [ title ] else [] in
        let count = height - List.length pinned in
        let first = Int.min (Int.max 0 (List.length details - 1)) m.account.scroll_offset in
        pinned @ (details |> List.drop first |> List.take count)
    | header :: rows ->
        let pinned = if height >= 2 || rows = [] then [ header ] else [] in
        let count = height - List.length pinned in
        let selected = List.find_index (fun line -> line.tone = Tone_selected_row) rows in
        let first = Int.max 0 (Option.value selected ~default:0 - count + 1) in
        pinned @ (rows |> List.drop first |> List.take count)

let footer_hint (m : Model.t) =
  if not (readable m) then None
  else
    match detail_account m with
    | Some acct -> (
        match removal_of m acct with
        | None ->
            Some
              (Say.make
                 ~ko:"[j/k] 스크롤 · [u] 운영자 키 · [o] 운영자 로그인 · [d] 삭제 · [Esc] 목록"
                 ~en:"[j/k] Scroll · [u] Operator key · [o] Operator login · [d] Remove · [Esc] List")
        | Some
            (Account_store.Removal_read
               { Wire_runtime.removal_state = Wire_runtime.Removal_removable _; _ }) ->
            Some
              (Say.make ~ko:"[d] 삭제 확인 · [j/k] 스크롤 · [Esc] 취소"
                 ~en:"[d] Confirm removal · [j/k] Scroll · [Esc] Cancel")
        | Some (Account_store.Removal_removing _) ->
            Some (Say.make ~ko:"[j/k] 스크롤" ~en:"[j/k] Scroll")
        | Some
            ( Account_store.Removal_reading
            | Account_store.Removal_read
                { Wire_runtime.removal_state = Wire_runtime.Removal_refused _; _ } ) ->
            Some (Say.make ~ko:"[j/k] 스크롤 · [Esc] 닫기" ~en:"[j/k] Scroll · [Esc] Close"))
    | None -> (
        match accounts m with
        | [] -> None
        | _ :: _ ->
            Some
              (Say.make
                 ~ko:"[j/k] 계정 · [Enter] 운영자 계정 자세히 · [u] 운영자 키 · [o] 운영자 로그인"
                 ~en:"[j/k] Account · [Enter] Operator account detail · [u] Operator key · [o] Operator login"))
