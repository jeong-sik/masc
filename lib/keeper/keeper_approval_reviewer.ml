module Entry = Keeper_approval_queue_rules_types
module Writer = Outside_text_writer

type route = Dashboard_gate | Keeper_review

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

let route ~state ~caller entry =
  let allowed via =
    Option.is_some (decide (from_session via (fun () -> Some (state, caller))) entry)
  in
  List.find_opt allowed [Dashboard_gate; Keeper_review]
;;

module For_testing = struct
  let dashboard identify = { via = Dashboard_gate; identify }
end
