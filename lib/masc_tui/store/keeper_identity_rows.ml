open Masc_tui_core
open Masc_tui_protocol

(* A service held under an account other than [default], or with an account
   whose catalog does not read, lists each of its accounts on a row of its own
   under the service's row. Refreshing and disconnecting then happen on an
   account's row, since the service's row reaches [default] alone. The switch
   is the service's on every row. *)
type identity_service_accounts =
  | Default_only  (** The service's row acts on [default]. *)
  | Account_rows_follow of { default_held : bool }
      (** Refresh and disconnect on the service's row reach no account; a
          login there still starts [default], the account it names, which
          [default_held] says is held or not. *)
  | Accounts_unlisted of string
      (** The service's row acts on [default]; the account folders did not list. *)

(** Whether the Keeper holds the [default] account of a service. *)
type identity_attachment =
  | Attached
  | Unattached
  | Attachment_unread
      (** The Keeper's services were not read, or the server could not read
          this one. *)

type keeper_identity_entry =
  | Identity_oauth of {
      provider : string;
      label : string;
      attachment : identity_attachment;
      switch : Wire_keeper_oauth.oauth_switch;
      accounts : identity_service_accounts;
    }
  | Identity_oauth_account of {
      provider : string;
      account : Wire_keeper_oauth.oauth_attached_account;
      switch : Wire_keeper_oauth.oauth_switch;
    }
  | Identity_github

let turned_switch ~provider = function
  | Wire_keeper_oauth.Switch_on -> Ok false
  | Wire_keeper_oauth.Switch_off -> Ok true
  | Wire_keeper_oauth.Switch_unreadable problem ->
      Error
        (Say.make
           ~ko:(Printf.sprintf "서버가 %s 스위치를 읽지 못해서 바꾸지 않았어요: %s" provider problem)
           ~en:
             (Printf.sprintf "The server could not read the %s switch, so it was not changed: %s"
                provider problem))
  | Wire_keeper_oauth.Switch_not_connected ->
      Error
        (Say.make
           ~ko:
             (Printf.sprintf "이 Keeper 는 %s 에 연결되어 있지 않아서 켜고 끌 것이 없어요. [l] 로 연결해요"
                provider)
           ~en:
             (Printf.sprintf
                "This Keeper is not connected to %s, so there is nothing to turn on or off. [l] \
                 connects it"
                provider))
  | Wire_keeper_oauth.Switch_unreported ->
      Error
        (Say.make
           ~ko:(Printf.sprintf "서버가 %s 스위치 상태를 알려 주지 않아서 바꾸지 않았어요" provider)
           ~en:
             (Printf.sprintf "The server did not say where the %s switch stands, so it was not changed"
                provider))

let keeper_identity_entries (m : Model.t) ~name : keeper_identity_entry list =
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  let attached_map :
      (string, Wire_keeper_oauth.oauth_attached_provider) Hashtbl.t =
    Hashtbl.create 8
  in
  (match Observed.to_option ks.oauth_attached with
  | Some snap ->
      List.iter
        (fun (p : Wire_keeper_oauth.oauth_attached_provider) ->
          Hashtbl.replace attached_map p.provider p)
        snap.providers
  | None -> ());
  let seen = Hashtbl.create 8 in
  let acc = ref [] in
  let push_service ~provider ~label ~attachment ~switch ~accounts =
    let apart = Wire_keeper_oauth.accounts_apart accounts in
    let accounts =
      match accounts, apart with
      | Wire_keeper_oauth.Accounts_unlisted problem, _ -> Accounts_unlisted problem
      | Wire_keeper_oauth.Accounts_listed _, [] -> Default_only
      | Wire_keeper_oauth.Accounts_listed _, (_ :: _ as rows) ->
          Account_rows_follow
            {
              default_held =
                List.exists
                  (fun account ->
                    String.equal
                      (Wire_keeper_oauth.oauth_account_name account)
                      Wire_keeper_oauth.default_account)
                  rows;
            }
    in
    acc := Identity_oauth { provider; label; attachment; switch; accounts } :: !acc;
    List.iter
      (fun account -> acc := Identity_oauth_account { provider; account; switch } :: !acc)
      apart
  in
  let attachment_of = function
    | Some true -> Attached
    | Some false -> Unattached
    | None -> Attachment_unread
  in
  (match Observed.to_option m.keeper_context.oauth_providers with
  | Some snap ->
      List.iter
        (fun (p : Wire_keeper_oauth.oauth_provider_row) ->
          if not (Hashtbl.mem seen p.id) then (
            Hashtbl.add seen p.id ();
            let attachment, switch, accounts =
              match Hashtbl.find_opt attached_map p.id with
              | Some a -> (attachment_of a.attached, a.switch, a.accounts)
              | None ->
                  ( (if Observed.is_value ks.oauth_attached then Unattached
                     else Attachment_unread)
                  , Wire_keeper_oauth.Switch_unreported
                  , Wire_keeper_oauth.Accounts_listed [] )
            in
            push_service ~provider:p.id ~label:p.label ~attachment ~switch ~accounts))
        snap.providers
  | None -> ());
  (match Observed.to_option ks.oauth_attached with
  | Some snap ->
      List.iter
        (fun (a : Wire_keeper_oauth.oauth_attached_provider) ->
          if not (Hashtbl.mem seen a.provider) then (
            Hashtbl.add seen a.provider ();
            push_service ~provider:a.provider ~label:a.provider_label
              ~attachment:(attachment_of a.attached) ~switch:a.switch ~accounts:a.accounts))
        snap.providers
  | None -> ());
  List.rev (Identity_github :: !acc)

(* Enter on a memory row opens its reading, unless a reading or a memory
   diagram is already open; with nothing selected it does [otherwise]. *)

let identity_row_of_entry = function
  | Identity_oauth { provider; _ } -> Keeper_context_store.Identity_row_service provider
  | Identity_oauth_account { provider; account; _ } ->
      Keeper_context_store.Identity_row_account
        { provider; account = Wire_keeper_oauth.oauth_account_name account }
  | Identity_github -> Keeper_context_store.Identity_row_github

let selected_identity_entry (m : Model.t) ~name =
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  let entries = keeper_identity_entries m ~name in
  Option.bind
    (Keeper_context_store.identity_row_index
       ~rows:(List.map identity_row_of_entry entries)
       ks.identity_selected)
    (List.nth_opt entries)

let keeper_identity_lines ~width ~name (m : Model.t) : Detail_text.styled_line list =
  let w = max 1 width in
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  let entries = keeper_identity_entries m ~name in
  (* A picked row that went highlights nothing. *)
  let sel =
    Option.value ~default:(-1)
      (Keeper_context_store.identity_row_index
         ~rows:(List.map identity_row_of_entry entries)
         ks.identity_selected)
  in
  let lines = ref [] in
  let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
  let push_all ?(tone = Detail_text.Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  push ~tone:Detail_text.Line_section ("Keeper Identity: " ^ name);
  if ks.oauth_auth_denied then
    push_all ~tone:Detail_text.Line_warn
      (Detail_text.wrap_lines ~width:w
         "  [CanAdmin required] OAuth identity endpoints returned 401/403");
  (match Observed.to_option m.keeper_context.oauth_providers with
  | Some p ->
      Option.iter
        (fun u ->
          push_all (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  OAuth callback: " u))
        p.callback_url;
      Option.iter
        (fun pr ->
          push_all ~tone:Detail_text.Line_warn
            (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  Callback problem: " pr))
        p.callback_problem
  | None -> ());
  push ~tone:Detail_text.Line_section "Providers & GitHub";
  List.iteri
    (fun idx entry ->
      let is_sel = idx = sel in
      let mark = if is_sel then ">" else " " in
      let tone = if is_sel then Detail_text.Line_selected else Detail_text.Line_plain in
      match entry with
      | Identity_oauth { provider; label; attachment; switch; accounts } ->
          let held =
            match attachment with
            | Attached -> "attached"
            | Unattached -> "unattached"
            | Attachment_unread -> "not read"
          in
          let st =
            match accounts with
            | Default_only -> held
            | Account_rows_follow { default_held = true } -> "per account"
            | Account_rows_follow { default_held = false } -> "per account · no default"
            | Accounts_unlisted _ -> held ^ " · ⚠ accounts unlisted"
          in
          let stand =
            match switch with
            | Wire_keeper_oauth.Switch_on -> "enabled"
            | Wire_keeper_oauth.Switch_off -> "disabled"
            | Wire_keeper_oauth.Switch_unreadable _ -> "⚠ switch unreadable"
            | Wire_keeper_oauth.Switch_not_connected | Wire_keeper_oauth.Switch_unreported ->
                "-"
          in
          push ~tone
            (Printf.sprintf "%s [OAuth] %s (%s) · %s · %s" mark label provider st
               stand)
      | Identity_oauth_account { account; _ } -> (
          match account with
          | Wire_keeper_oauth.Account_held
              { account; tool_count; login_ended_at = None; shared_by } ->
              push ~tone
                (Printf.sprintf "%s     └ %s · tools: %d%s" mark account tool_count
                   (match shared_by with
                   | None -> ""
                   | Some keepers -> Printf.sprintf " · shared by %d" keepers))
          | Wire_keeper_oauth.Account_held { account; login_ended_at = Some _; _ } ->
              push
                ~tone:(if is_sel then Detail_text.Line_selected else Detail_text.Line_warn)
                (Printf.sprintf "%s     └ %s · ⚠ sign in again" mark account)
          | Wire_keeper_oauth.Account_unreadable { account; problem } ->
              push
                ~tone:(if is_sel then Detail_text.Line_selected else Detail_text.Line_warn)
                (Printf.sprintf "%s     └ %s · ⚠ %s" mark account problem))
      | Identity_github ->
          let gh_s =
            if ks.github_auth_denied then "CanAdmin required (401/403)"
            else
              match ks.github_identity with
              (* The read goes out when this tab opens: until its reply the
                 slot is unreported. *)
              | Observed.Loading _ | Observed.Unreported -> "loading..."
              | Observed.Absent -> "not reported"
              | Observed.Failed { reason; _ } -> "read error: " ^ reason
              | Observed.Value { data = g; _ } ->
                  let eff =
                    if g.effective.authenticated then
                      "@" ^ Option.value ~default:"ok" g.effective.login
                    else "unauthenticated"
                  in
                  Printf.sprintf "%s (%s)" eff g.hostname
          in
          push ~tone (Printf.sprintf "%s [GitHub] %s" mark gh_s))
    entries;
  (match ks.oauth_pending_login with
  | Some { Keeper_context_store.login = Wire_keeper_oauth.Oauth_login_exchange ex; _ } ->
      push ~tone:Detail_text.Line_section
        (Printf.sprintf "OAuth Login Pending (%s · attempt=%s)"
           ex.provider_label ex.attempt_id);
      push_all (Detail_text.wrap_lines ~width:w ("  URL: " ^ (ex.authorize_url :> string)));
      push "  Press [y] to copy URL · [L] to check attempt status"
  | Some { Keeper_context_store.login = Wire_keeper_oauth.Oauth_login_direct d; _ } ->
      push
        (Printf.sprintf "  OAuth direct (%s): %d tools · %s" d.provider_label
           d.tool_count d.message)
  | None -> ());
  (match ks.oauth_attempt_status with
  | Some st ->
      push
        (Printf.sprintf "  Attempt status: %s%s" st.kind
           (match st.detail with Some d -> " · " ^ d | None -> ""))
  | None -> ());
  (match Observed.to_option ks.oauth_attached with
  | Some att ->
      List.iter
        (fun (p : Wire_keeper_oauth.oauth_attached_provider) ->
          (* [tools] are the default account's catalog. *)
          let owner =
            match Wire_keeper_oauth.accounts_apart p.accounts with
            | [] -> p.provider
            | _ :: _ -> p.provider ^ " · " ^ Wire_keeper_oauth.default_account
          in
          let push_problem ~label problem =
            push_all ~tone:Detail_text.Line_warn
              (Detail_text.wrap_prefixed_lines ~width:w ~prefix:("  [" ^ label ^ " problem]: ") problem)
          in
          (* The row's own problem is default's, so it comes first, as
             default's row does. *)
          Option.iter (push_problem ~label:owner) p.problem;
          (match p.switch with
          | Wire_keeper_oauth.Switch_unreadable problem ->
              push_problem ~label:(p.provider ^ " switch") problem
          | Wire_keeper_oauth.Switch_on | Wire_keeper_oauth.Switch_off
          | Wire_keeper_oauth.Switch_not_connected | Wire_keeper_oauth.Switch_unreported -> ());
          (match p.accounts with
          | Wire_keeper_oauth.Accounts_unlisted pr ->
              push_problem ~label:(p.provider ^ " accounts") pr
          | Wire_keeper_oauth.Accounts_listed accounts ->
              (* An account's row cuts its reason to the width; here it wraps
                 whole. *)
              List.iter
                (function
                  | Wire_keeper_oauth.Account_unreadable { account; problem }
                    when not (String.equal account Wire_keeper_oauth.default_account) ->
                      push_problem
                        ~label:(Wire_keeper_oauth.account_scoped ~provider:p.provider ~account)
                        problem
                  | Wire_keeper_oauth.Account_held
                      { account; login_ended_at = Some _; shared_by; _ } ->
                      push_problem
                        ~label:(Wire_keeper_oauth.account_scoped ~provider:p.provider ~account)
                        (match shared_by with
                        | None -> "masc cannot renew this login; sign in again"
                        | Some keepers ->
                            Printf.sprintf
                              "masc cannot renew this login; sign in again once, on any of \
                               the %d Keepers that share it"
                              keepers)
                  | Wire_keeper_oauth.Account_held
                      { account; login_ended_at = None; shared_by = Some keepers; _ } ->
                      push_all
                        (Detail_text.wrap_lines ~width:w
                           (Printf.sprintf
                              "  [%s]: %d Keepers share this login; signing in again changes \
                               it for all of them"
                              (Wire_keeper_oauth.account_scoped ~provider:p.provider ~account)
                              keepers))
                  | Wire_keeper_oauth.Account_unreadable _
                  | Wire_keeper_oauth.Account_held
                      { login_ended_at = None; shared_by = None; _ } ->
                      ())
                accounts);
          if p.tools <> [] then
            push_all
              (Detail_text.wrap_lines ~width:w
                 (Printf.sprintf "  [%s tools (%d)]: %s" owner
                    (List.length p.tools) (String.concat ", " p.tools))))
        att.providers
  | None -> ());
  push ~tone:Detail_text.Line_section "GitHub Identity Detail";
  if ks.github_auth_denied then
    push ~tone:Detail_text.Line_warn
      "  [CanAdmin required] GitHub identity endpoint returned 401/403"
  else (
    match ks.github_identity with
    | Observed.Failed { reason; _ } ->
        push_all ~tone:Detail_text.Line_warn
          (Detail_text.wrap_lines ~width:w ("  read error: " ^ reason))
    | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
        push "  (loading /api/v1/keepers/:name/github-identity...)"
    | Observed.Value { data = g; _ } ->
        push
          (Printf.sprintf "  Host: %s · Scope: %s" g.hostname
             g.effective_probe_scope);
        push
          (Printf.sprintf "  Stored: %s (%s) · Effective: %s (%s)"
             (if g.stored.authenticated then "auth" else "none")
             (Option.value ~default:"-" g.stored.login)
             (if g.effective.authenticated then "auth" else "none")
             (Option.value ~default:"-" g.effective.login));
        if g.effective.scopes <> [] then
          push ("  Scopes: " ^ String.concat ", " g.effective.scopes);
        Option.iter
          (fun e -> push ~tone:Detail_text.Line_warn ("  Effective error: " ^ e))
          g.effective.error);
  if
    ks.github_login.running
    || Option.is_some ks.github_login.device_url
    || Option.is_some ks.github_login.device_code
    || ks.github_login.output_lines <> []
    || Option.is_some ks.github_login.error
  then (
    push ~tone:Detail_text.Line_section
      (Printf.sprintf "GitHub Device Flow (%s)"
         (if ks.github_login.running then "running..." else "finished"));
    Option.iter
      (fun u ->
        push_all
          (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  Verification URL: "
             (u : External_url.t :> string)))
      ks.github_login.device_url;
    Option.iter
      (fun c ->
        push_all ~tone:Detail_text.Line_ok
          (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  One-time code: "
             (c ^ "  ([y] copy code)")))
      ks.github_login.device_code;
    Option.iter
      (fun e ->
        push_all ~tone:Detail_text.Line_warn
          (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  Error: " e))
      ks.github_login.error;
    List.iter
      (fun ln -> push_all (Detail_text.wrap_lines ~width:w ("  | " ^ ln)))
      (List.take 12 (List.rev ks.github_login.output_lines)));
  List.rev !lines
