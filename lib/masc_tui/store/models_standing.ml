open Masc_tui_core
open Masc_tui_protocol
open Wire_models
module Standing = Wire_runtime_standing

type tone = Ready | Resting | Needs_person | Off

(* Over by itself: an allowance fills again, and so does a rate. *)
let is_rest : Standing.cause option -> bool = function
  | Some (Cause_rate | Cause_window) -> true
  | Some
      ( Cause_payment | Cause_credential | Cause_provider | Cause_connection
      | Cause_request | Cause_key_missing | Cause_program_missing )
  | None ->
      false

let tone ~enabled (standing : Standing.t option) =
  match standing with
  | Some { state; cause; _ } when enabled -> (
      match state with
      | Verified | Unverified -> Ready
      | Blocked | Deferred -> Resting
      | Blocked_account -> if is_rest cause then Resting else Needs_person)
  | Some _ | None -> Off

type help = New_login | New_key | Its_environment

let credential (service : service) (account : account) =
  match service.kind, account.billing with
  | Client, Subscription -> New_login
  | Client, (Api_key | Local) -> Its_environment
  | Api, (Subscription | Api_key | Local) -> New_key

let wants service (account : account) =
  match
    ( tone ~enabled:account.enabled account.standing
    , Option.bind account.standing (fun (s : Standing.t) -> s.cause) )
  with
  | Needs_person, Some Cause_credential -> Some (credential service account)
  | Needs_person, Some Cause_key_missing -> (
      match credential service account with
      | Its_environment -> Some Its_environment
      | New_login | New_key -> Some New_key)
  | ( Needs_person
    , ( Some
          ( Cause_rate | Cause_window | Cause_payment | Cause_provider
          | Cause_connection | Cause_request | Cause_program_missing )
      | None ) )
  | (Ready | Resting | Off), _ ->
      None

let has_no_program (account : account) =
  tone ~enabled:account.enabled account.standing = Needs_person
  && Option.bind account.standing (fun (s : Standing.t) -> s.cause)
     = Some Cause_program_missing

let not_here (service : service) =
  Say.make
    ~ko:(Printf.sprintf "이 컴퓨터에 %s 프로그램이 없습니다" service.label)
    ~en:(service.label ^ " is not installed on this machine")

let is_unsure (step : step option) ~runtime_id =
  let failed (call : call) =
    match call.standing with
    | Some { state = Blocked | Deferred | Blocked_account; _ } -> true
    | Some { state = Verified | Unverified; _ } | None -> false
  in
  let is_it (c : call) = String.equal c.runtime_id runtime_id && failed c in
  Option.fold ~none:false ~some:(fun (s : step) -> List.exists is_it s.calls) step

let credential_of about = Option.map (fun (service, account) -> credential service account) about

(* Why it does not answer, or what a person has to do about it. *)
let why (about : (service * account) option) : Standing.cause option -> Say.t = function
  | Some Cause_rate ->
      Say.make ~ko:"요청 속도 한도에 도달했습니다" ~en:"Rate limit reached"
  | Some Cause_window -> Say.make ~ko:"사용량 한도에 도달했습니다" ~en:"Usage limit reached"
  | Some Cause_payment -> Say.make ~ko:"구독과 결제를 확인하세요" ~en:"Check subscription and billing"
  | Some Cause_credential -> (
      match credential_of about with
      | Some New_key -> Say.make ~ko:"API 키를 교체하세요" ~en:"Replace the API key"
      | Some Its_environment ->
          Say.make ~ko:"인증이 거절되었습니다" ~en:"Authentication was rejected"
      | Some New_login | None -> Say.make ~ko:"로그인이 필요합니다" ~en:"Sign-in required")
  | Some Cause_key_missing -> (
      match credential_of about with
      | Some Its_environment -> Say.make ~ko:"API 키가 설정되어 있지 않습니다" ~en:"API key is missing"
      | Some (New_login | New_key) | None ->
          Say.make ~ko:"API 키를 입력하세요" ~en:"Enter an API key")
  | Some Cause_program_missing ->
      Option.fold about
        ~none:
          (Say.make ~ko:"이 컴퓨터에 프로그램이 설치되어 있지 않습니다"
             ~en:"Program is not installed on this machine")
        ~some:(fun (service, (_ : account)) -> not_here service)
  | Some Cause_request ->
      Say.make ~ko:"제공자가 요청을 거절했습니다" ~en:"Provider rejected the request"
  | Some Cause_provider ->
      Say.make ~ko:"제공자가 응답하지 않았습니다" ~en:"Provider did not respond"
  | Some Cause_connection -> Say.make ~ko:"제공자에 연결하지 못했습니다" ~en:"Could not connect to provider"
  | None -> Say.make ~ko:"응답하지 못했습니다" ~en:"Did not respond"

(* When it is called again. Until a time its provider said, it is not. A time
   MASC set itself only puts it behind every other account. *)
let called_again ~(clock : Models_words.clock) = function
  | Some (time, (by : Standing.until_by)) when time > clock.now -> (
      let time = Models_words.at clock time in
      match by with
      | By_provider ->
          Say.make ~ko:(time.ko ^ "에 다시 사용 가능합니다") ~en:("Available again " ^ time.en)
      | By_masc ->
          Say.make ~ko:(time.ko ^ "까지 후순위로 호출합니다") ~en:("Deprioritized until " ^ time.en))
  | Some _ | None ->
      Say.make ~ko:"차례가 오면 다시 시도합니다" ~en:"Retried when its turn comes"

(* What the server says of an account that something calls. *)
let judged ~clock about ({ state; cause; until } : Standing.t) =
  let why = why about in
  match state, until with
  | Verified, _ -> Say.make ~ko:"사용 가능합니다" ~en:"Available"
  | Unverified, _ -> Say.make ~ko:"아직 확인 기록이 없습니다" ~en:"Unverified"
  | Blocked, _ -> why cause
  (* A person has to help, whatever the time is. *)
  | Blocked_account, _ when not (is_rest cause) -> why cause
  | (Deferred | Blocked_account), None ->
      Say.concat ~sep:". " [ why cause; called_again ~clock until ]
  (* Of a rest its end is enough to say, but a payment can be settled before. *)
  | (Deferred | Blocked_account), Some _ ->
      let again = called_again ~clock until in
      if cause = Some Standing.Cause_payment then
        Say.concat ~sep:". " [ Say.make ~ko:"결제가 거절되었습니다" ~en:"Payment failed"; again ]
      else again

let unknown = Say.make ~ko:"상태를 확인할 수 없습니다" ~en:"Status unknown"

(* The server judges no account that nothing calls, and calls no step it
   refuses. An account that some other step does call is only unknown for now, and
   so is each of them while the server does not run the settings there are. *)
let account ~clock settings (account : account) =
  let is_not_run =
    match Models_rows.halt settings with
    | Some (Not_read_yet | Not_accepted _) -> true
    | Some No_model | None -> false
  in
  let is_called (_, _, (step : step)) =
    Option.is_none step.refusal
    && List.exists (fun (c : call) -> String.equal c.account account.name) step.calls
  in
  if not account.enabled then Say.make ~ko:"꺼져 있습니다" ~en:"Disabled"
  else
    match account.standing with
    | Some standing -> judged ~clock (Models_words.account_named settings account.name) standing
    | None
      when is_not_run
           || List.exists is_called (Models_edit.every_step settings) ->
        unknown
    | None -> Say.make ~ko:"사용하는 곳이 없습니다" ~en:"Not used anywhere"

let refused ~clock (account : account) =
  match tone ~enabled:account.enabled account.standing, account.refused_at with
  | Needs_person, Some at ->
      let ago = Models_words.ago clock at in
      Some (Say.make ~ko:(ago.ko ^ " 제공자가 거절") ~en:("Refused by the provider " ^ ago.en))
  | Needs_person, None | (Ready | Resting | Off), _ -> None

(* What follows the name of an account that was refused. *)
let turned_away = function
  | Some New_login | None ->
      Say.make ~ko:"로그인이 필요합니다" ~en:"Sign-in required"
  | Some Its_environment -> Say.make ~ko:"인증이 거절되었습니다" ~en:"Authentication rejected"
  | Some New_key -> Say.make ~ko:"API 키 교체가 필요합니다" ~en:"API key replacement required"

let has_none_here =
  Say.make ~ko:"이 컴퓨터에 프로그램이 없습니다" ~en:"Program not installed on this machine"

(* Several accounts share a line there, so each says one thing: when it is
   called again, or else what is wrong. *)
let named ~clock settings (name, (standing : Standing.t)) =
  let about = Models_words.account_named settings name in
  let says =
    match standing with
    | { state = Blocked | Deferred | Blocked_account; cause; until } ->
        if is_rest cause && Option.is_some until then called_again ~clock until
        else if cause = Some Cause_credential then turned_away (credential_of about)
        else if cause = Some Cause_program_missing then has_none_here
        else why about cause
    | { state = Verified | Unverified; _ } -> judged ~clock about standing
  in
  let account = Models_words.account settings name in
  Say.make
    ~ko:(Printf.sprintf "「%s」(%s)" account says.ko)
    ~en:(Printf.sprintf "%s (%s)" account (String.uncapitalize_ascii says.en))

let back ~clock at =
  let at = Models_words.at clock at in
  Say.make ~ko:(at.ko ^ "에 다시 사용 가능합니다.") ~en:(Printf.sprintf "Available again %s." at.en)

let no_account =
  (Needs_person, [ Say.make ~ko:"활성화된 계정이 없습니다" ~en:"No enabled account" ])

(* A step that calls nobody. An account is not called twice for the same model,
   so a step has none left when the steps before it called them all. Nothing is
   wrong then: the step only never gets its turn. *)
let silent (settings : Wire_models.t) (spec : spec) =
  let service =
    List.find_opt (fun (s : service) -> String.equal s.name spec.service) settings.services
  in
  let is_asked (a : account) =
    match spec.accounts with
    | Some own -> List.exists (String.equal a.name) own
    | None -> Option.is_some a.place
  in
  match service with
  | None -> no_account
  | Some { undecided = true; _ } when Option.is_none spec.accounts ->
      (Needs_person, [ Say.make ~ko:"계정 순서를 정하세요" ~en:"Set the account order" ])
  | Some { accounts; _ } ->
      if List.exists (fun (a : account) -> a.enabled && is_asked a) accounts then
        ( Off
        , [ Say.make ~ko:"앞 단계에서 이미 호출합니다" ~en:"Already called in an earlier step" ] )
      else no_account

(* When an account is called, the soonest first (RFC provider-path-rest, K1 and
   K4). One that is called in vain waits for a person. *)
type turn = In_its_place | After_the_others | At_its_time | In_vain | Untold

(* With the time, where the provider said one. *)
let turn (standing : Standing.t option) =
  match standing with
  | None -> (Untold, None)
  | Some { state = Verified | Unverified; _ } -> (In_its_place, None)
  | Some { state = Blocked; _ } -> (After_the_others, None)
  | Some { state = Blocked_account; cause; _ } when not (is_rest cause) -> (In_vain, None)
  | Some { state = Deferred | Blocked_account; until; _ } -> (
      match until with
      | Some (at, By_provider) -> (At_its_time, Some at)
      | Some (_, By_masc) -> (After_the_others, None)
      | None -> (In_its_place, None))

(* The account that is called soonest speaks for the others. *)
let speaker standing_of first rest =
  let sooner best it =
    if compare (turn (standing_of it)) (turn (standing_of best)) < 0 then it else best
  in
  List.fold_left sooner first rest

let called ~clock settings (step : step) =
  let on = List.filter (fun (c : call) -> c.enabled) step.calls in
  let is_ready (c : call) = tone ~enabled:true c.standing = Ready in
  match on with
  | [] when step.calls = [] -> silent settings step.spec
  | [] -> no_account
  | _ :: _ when List.exists is_ready on -> (Ready, [])
  | first :: rest -> (
      let call = speaker (fun (c : call) -> c.standing) first rest in
      match call.standing with
      | None -> (Off, [ unknown ])
      | Some { cause; until; _ } -> (
          let tone = tone ~enabled:true call.standing in
          match tone, until with
          | Resting, Some (_, by) ->
              let again = called_again ~clock until in
              let ways =
                match by with
                | By_provider ->
                    [ Say.make ~ko:("휴식 중, " ^ again.ko) ~en:("Resting. " ^ again.en); again ]
                | By_masc -> [ again ]
              in
              (tone, ways)
          | Resting, None | (Ready | Needs_person | Off), _ ->
              (tone, [ why (Models_words.account_named settings call.account) cause ])))

let step ~clock settings (step : step) =
  match step.refusal with
  | Some _ ->
      ( Needs_person
      , [ Say.make ~ko:"설정이 맞지 않아 건너뜁니다" ~en:"Skipped due to invalid configuration" ] )
  | None -> called ~clock settings step

let is_asked (service : service) (a : account) =
  a.enabled && (service.undecided || Option.is_some a.place)

let is_away (a : account) =
  match tone ~enabled:true a.standing with
  | Resting | Needs_person -> true
  | Ready | Off -> false

let roomiest ~(clock : Models_words.clock) (service : service) =
  let limit (a : account) =
    if is_asked service a && not (is_away a) then
      Option.map
        (fun (name, used) -> (a, name, used))
        (Models_usage.tightest ~now:clock.now a)
    else None
  in
  let roomier least ((_, _, used) as one) =
    match least with
    | Some (_, _, other) when other <= used -> least
    | Some _ | None -> Some one
  in
  List.filter_map limit service.accounts |> List.fold_left roomier None

let away ~clock settings (service : service) =
  match List.filter (is_asked service) service.accounts with
  | first :: rest when List.for_all is_away (first :: rest) ->
      let speaks = speaker (fun (a : account) -> a.standing) first rest in
      let tone = tone ~enabled:true speaks.standing in
      let shorter =
        match tone with
        | Resting -> [ Say.make ~ko:"나중에 호출합니다" ~en:"called later" ]
        | Needs_person -> [ Say.make ~ko:"확인이 필요합니다" ~en:"needs attention" ]
        | Ready | Off -> []
      in
      Some (tone, account ~clock settings speaks :: shorter)
  | [] | _ :: _ -> None

let returns (settings : Wire_models.t) =
  let of_standing (s : Standing.t option) =
    Option.to_list (Option.map fst (Option.bind s (fun s -> s.until)))
  in
  let of_account (a : account) =
    of_standing a.standing @ List.filter_map (fun (u : usage) -> u.resets_at) a.usage
  in
  List.concat
    [
      List.concat_map
        (fun (s : service) -> List.concat_map of_account s.accounts)
        settings.services;
      List.concat_map
        (fun (_, _, (s : step)) ->
          List.concat_map (fun (c : call) -> of_standing c.standing) s.calls)
        (Models_edit.every_step settings);
      List.filter_map (fun (o : order) -> o.resumes_at) settings.orders;
      List.filter_map (fun (k : keeper) -> k.resumes_at) settings.keepers;
      List.filter_map (fun (j : job) -> j.resumes_at) settings.jobs;
    ]
