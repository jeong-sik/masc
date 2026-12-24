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

(* What each client is called ends in a vowel, so the particle is always the same. *)
let not_here (service : service) =
  Say.make
    ~ko:(service.label ^ "가 이 컴퓨터에 없습니다")
    ~en:(service.label ^ " is not on this computer")

let not_at_its_command (service : service) =
  Say.make
    ~ko:
      (Printf.sprintf
         "설정 파일의 command가 가리키는 자리에 %s가 없습니다. command를 고치세요." service.label)
    ~en:
      (Printf.sprintf "%s is not where command in the settings file points. Correct command."
         service.label)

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
      Say.make ~ko:"한꺼번에 너무 많이 불렀습니다" ~en:"Called too often at once"
  | Some Cause_window -> Say.make ~ko:"한도를 다 썼습니다" ~en:"Allowance used up"
  | Some Cause_payment -> Say.make ~ko:"결제를 확인하세요" ~en:"Check the payment"
  | Some Cause_credential -> (
      match credential_of about with
      | Some New_key -> Say.make ~ko:"키를 바꾸세요" ~en:"Replace its key"
      | Some Its_environment ->
          Say.make ~ko:"이 계정이 거절됐습니다" ~en:"This account was refused"
      | Some New_login | None -> Say.make ~ko:"로그인이 필요합니다" ~en:"You need to sign in")
  | Some Cause_key_missing -> (
      match credential_of about with
      | Some Its_environment -> Say.make ~ko:"키가 없습니다" ~en:"It has no key"
      | Some (New_login | New_key) | None ->
          Say.make ~ko:"API 키를 넣으세요" ~en:"Add an API key")
  | Some Cause_program_missing ->
      Option.fold about
        ~none:
          (Say.make ~ko:"프로그램이 이 컴퓨터에 없습니다"
             ~en:"Its program is not on this computer")
        ~some:(fun (service, (_ : account)) -> not_here service)
  | Some Cause_request ->
      Say.make ~ko:"서비스가 요청을 모두 거절합니다" ~en:"The service refuses every request"
  | Some Cause_provider ->
      Say.make ~ko:"서비스가 답하지 않았습니다" ~en:"The service did not answer"
  | Some Cause_connection -> Say.make ~ko:"연결하지 못했습니다" ~en:"Could not connect"
  | None -> Say.make ~ko:"답하지 못했습니다" ~en:"It did not answer"

(* When it is called again. Until a time its provider said, it is not. A time
   MASC set itself only puts it behind every other account. *)
let called_again ~(clock : Models_words.clock) = function
  | Some (time, (by : Standing.until_by)) when time > clock.now -> (
      let time = Models_words.at clock time in
      match by with
      | Until_by_provider ->
          Say.make ~ko:(time.ko ^ "에 돌아옵니다") ~en:("Back " ^ time.en)
      | Until_by_masc ->
          Say.make ~ko:(time.ko ^ "까지 맨 나중에 부릅니다") ~en:("Called last until " ^ time.en))
  | Some _ | None ->
      Say.make ~ko:"차례가 오면 다시 불러 봅니다" ~en:"Tried again in its turn"

(* What the server says of an account that something calls. *)
let judged ~clock about ({ state; cause; until } : Standing.t) =
  let why = why about in
  match state, until with
  | Verified, _ -> Say.make ~ko:"쓸 수 있습니다" ~en:"Ready"
  | Unverified, _ -> Say.make ~ko:"아직 써 보지 않았습니다" ~en:"Not used yet"
  | Blocked, _ -> why cause
  (* A person has to help, whatever the time is. *)
  | Blocked_account, _ when not (is_rest cause) -> why cause
  | (Deferred | Blocked_account), None ->
      Say.concat ~sep:". " [ why cause; called_again ~clock until ]
  (* Of a rest its end is enough to say, but a payment can be settled before. *)
  | (Deferred | Blocked_account), Some _ ->
      let again = called_again ~clock until in
      if cause = Some Standing.Cause_payment then
        Say.concat ~sep:". " [ Say.make ~ko:"결제가 막혔습니다" ~en:"Payment refused"; again ]
      else again

let unknown = Say.make ~ko:"상태를 모릅니다" ~en:"State unknown"

(* The server judges no account that nothing calls, and calls no step it
   refuses. An account that some other step does call is only unknown for now, and
   so is each of them while the server runs no settings: something that is no
   order may call it. *)
let account ~clock settings (account : account) =
  let is_called (_, _, (step : step)) =
    Option.is_none step.refusal
    && List.exists (fun (c : call) -> String.equal c.account account.name) step.calls
  in
  if not account.enabled then Say.make ~ko:"꺼 두었습니다" ~en:"Turned off"
  else
    match account.standing with
    | Some standing -> judged ~clock (Models_words.account_named settings account.name) standing
    | None
      when Option.is_some (Models_rows.halt settings)
           || List.exists is_called (Models_edit.every_step settings) ->
        unknown
    | None -> Say.make ~ko:"부르는 곳이 없습니다" ~en:"Nothing calls it"

let refused ~clock (account : account) =
  match tone ~enabled:account.enabled account.standing, account.refused_at with
  | Needs_person, Some at ->
      let ago = Models_words.ago clock at in
      Some (Say.make ~ko:(ago.ko ^ " 거절") ~en:("Refused " ^ ago.en))
  | Needs_person, None | (Ready | Resting | Off), _ -> None

(* What follows the name of an account that was refused. *)
let turned_away = function
  | Some New_login | None ->
      Say.make ~ko:"계정에 로그인이 필요합니다" ~en:"Needs you to sign in"
  | Some Its_environment -> Say.make ~ko:"계정이 거절됐습니다" ~en:"Was refused"
  | Some New_key -> Say.make ~ko:"계정의 키를 바꾸세요" ~en:"Needs another key"

let has_none_here =
  Say.make ~ko:"계정의 프로그램이 이 컴퓨터에 없습니다" ~en:"Has no program on this computer"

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
  Say.make ~ko:(account ^ " " ^ says.ko)
    ~en:(account ^ " " ^ String.uncapitalize_ascii says.en)

let back ~clock at =
  let at = Models_words.at clock at in
  Say.make ~ko:(at.ko ^ "에 돌아옵니다.") ~en:(Printf.sprintf "Back %s." at.en)

let no_account =
  (Needs_person, [ Say.make ~ko:"켜진 계정이 없습니다" ~en:"No account is on" ])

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
      (Needs_person, [ Say.make ~ko:"계정 순서를 정하세요" ~en:"Put its accounts in order" ])
  | Some { accounts; _ } ->
      if List.exists (fun (a : account) -> a.enabled && is_asked a) accounts then
        ( Off
        , [ Say.make ~ko:"앞 번호에서 이미 부릅니다" ~en:"Already called by an earlier step" ] )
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
      | Some (at, Until_by_provider) -> (At_its_time, Some at)
      | Some (_, Until_by_masc) -> (After_the_others, None)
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
                | Until_by_provider ->
                    [ Say.make ~ko:("쉬는 중, " ^ again.ko) ~en:("Resting. " ^ again.en); again ]
                | Until_by_masc -> [ again ]
              in
              (tone, ways)
          | Resting, None | (Ready | Needs_person | Off), _ ->
              (tone, [ why (Models_words.account_named settings call.account) cause ])))

let step ~clock settings (step : step) =
  match step.refusal with
  | Some _ ->
      ( Needs_person
      , [ Say.make ~ko:"설정이 맞지 않아 건너뜁니다" ~en:"Skipped: its settings do not fit" ] )
  | None -> called ~clock settings step

let away ~clock settings (service : service) =
  let is_asked (a : account) =
    a.enabled && (service.undecided || Option.is_some a.place)
  in
  let is_away (a : account) =
    match tone ~enabled:true a.standing with
    | Resting | Needs_person -> true
    | Ready | Off -> false
  in
  match List.filter is_asked service.accounts with
  | first :: rest when List.for_all is_away (first :: rest) ->
      let speaks = speaker (fun (a : account) -> a.standing) first rest in
      let tone = tone ~enabled:true speaks.standing in
      let shorter =
        match tone with
        | Resting -> [ Say.make ~ko:"나중에 부릅니다" ~en:"called later" ]
        | Needs_person -> [ Say.make ~ko:"확인이 필요합니다" ~en:"needs a look" ]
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
