module Entry = Keeper_approval_queue_rules_types
module Writer = Outside_text_writer

type route = Dashboard_gate | Keeper_review

let route_name = function
  | Dashboard_gate -> "DASHBOARD_GATE"
  | Keeper_review -> "KEEPER_REVIEW"
;;

let may_read_original = function
  | Some Dashboard_gate -> true
  | Some Keeper_review | None -> false
;;

let subject route ~state ~(caller : Auth_gate.authenticated) ~keeper =
  match route with
  | Dashboard_gate -> Keeper_access.gate_decider ~state ~caller ~keeper
  | Keeper_review ->
    match caller.binding, caller.principal with
    | Auth_gate.Session _, Authz_types.Principal.Human user
      when Auth_gate.is_human_member caller
           && Keeper_access.check ~state ~caller:(Caller caller) ~scope:Private_mutate ~keeper ->
      Some user
    | (Session _ | Pat _ | Service_credential _ | Player_credential _),
      (Human _ | Service _) -> None
;;

let accepts route (entry : Entry.pending_approval) user =
  match route, Keeper_gate_types.scoped_review entry.tool_name with
  | Keeper_review, (None | Some Judge_first) -> false
  | Dashboard_gate, None -> true
  | (Keeper_review | Dashboard_gate), Some Person_only
  | Dashboard_gate, Some Judge_first ->
    match entry.continuation_channel with
    | Slack _ ->
      let keeper = entry.keeper_name in
      let facts = Writer.read_facts (Runtime_account_access.keeper_access_environment ()) ~keeper in
      (match Writer.slack_review_authority facts ~keeper (Outside_text_laws.Masc_person user) with
       | Slack_owner _ -> true
       | Not_slack_owner | Authority_unavailable | Slack_app_verifying -> false)
    | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ -> true
;;

type t =
  { via : route
  ; identify : keeper:string -> Authz_types.User_id.t option
  }

let from_session via read =
  let identify ~keeper =
    Option.bind (read ()) (fun (state, caller) -> subject via ~state ~caller ~keeper)
  in
  { via; identify }
;;

let decide reviewer (entry : Entry.pending_approval) =
  match reviewer.identify ~keeper:entry.keeper_name with
  | Some user when accepts reviewer.via entry user -> Some user
  | Some _ | None -> None
;;

let route ~state ~caller (entry : Entry.pending_approval) =
  (* A dashboard decider already has every Keeper review permission.
     A failed owner check is final, including while an app is verifying. *)
  let keeper = entry.keeper_name in
  let via, user =
    match subject Dashboard_gate ~state ~caller ~keeper with
    | Some _ as user -> Dashboard_gate, user
    | None -> Keeper_review, subject Keeper_review ~state ~caller ~keeper
  in
  match user with
  | Some user when accepts via entry user -> Some via
  | Some _ | None -> None
;;

module For_testing = struct
  let dashboard identify = { via = Dashboard_gate; identify }
end
