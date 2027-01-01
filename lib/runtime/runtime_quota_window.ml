(** Process-local provider quota windows.  See the [.mli] for the contract.

    Implementation notes, mirroring {!Runtime_candidate_backpressure}:

    - Active entries and weakly held publication history share a
      [Stdlib.Mutex]. Publishers may run outside Eio fibers.
    - Expiry is lazy against the provider-stated [resets_at] or an
      observation's [rests_until]; a read changes nothing.  [now] is a
      parameter of every read rather than a wall-clock read so the ordering
      decision is testable without stubbing time. *)

type official_client =
  | Claude_code_client
  | Codex_client
  | Acp_client of Runtime_acp_driver.driver

(* Part of the persisted scope ID: a changed name starts a new history. *)
let official_client_name = function
  | Claude_code_client -> "claude-code"
  | Codex_client -> "codex-app-server"
  | Acp_client driver -> "acp:" ^ Runtime_acp_driver.driver_to_string driver
;;

type scope =
  | Provider_row of string
  | Credential_env of string
  | Credential_file of string
  | Official_client_home of official_client * string
  | Person_api_key of Authz_types.Provider_account_id.t

let scope_equal left right =
  match left, right with
  | Provider_row a, Provider_row b
  | Credential_env a, Credential_env b
  | Credential_file a, Credential_file b -> String.equal a b
  | Official_client_home (a_client, a_home), Official_client_home (b_client, b_home) ->
    String.equal (official_client_name a_client) (official_client_name b_client)
    && String.equal a_home b_home
  | Person_api_key a, Person_api_key b -> Authz_types.Provider_account_id.equal a b
  | (Provider_row _ | Credential_env _ | Credential_file _
    | Official_client_home _ | Person_api_key _), _ -> false
;;

module Scope = struct
  type t = scope
  let equal = scope_equal
  let hash = Hashtbl.hash
end

(* Keep a single weak key per live account. A sibling or an in-flight
   attempt on the old catalog can outlive the row that answered. *)
module Scope_table = Hashtbl.Make (Scope)
module Keys = Weak.Make (Scope)
module Answers = Runtime_scope_answers.Make (Scope)
let intern =
  let keys = Keys.create 16 in
  let lock = Stdlib.Mutex.create () in
  fun key -> Stdlib.Mutex.protect lock (fun () -> Keys.merge keys key)

(* Two facts, not one duration. [Until] is the provider's own reset time.
   [Observed] is a spent quota that stated no reset. It rests the scope for
   the hard-quota fallback ([path_rest_sec] of [Hard_quota] without a hint,
   the operator's declared cap) from the moment it was noted, and the next
   success on the scope clears it sooner (RFC-provider-path-rest §3.3).
   Coarse 429 evidence does not establish this credential ownership and uses
   candidate backpressure. Who set the entry is kept with it: a refusal
   without a reset leaves a question a usage read may still answer with a
   date, and a read that found no reset has answered it. The refusal keeps
   the typed constructor that refused, so a 402 and a spent usage window stay
   two facts for whoever shows the scope. *)
type refusal = Keeper_runtime_failure_route.hard_quota_source =
  | Payment_refused
  | Provider_quota_refused

type cause =
  | Refused of refusal
  | Usage_read

(* A reset the provider stated. [noted_at] is when the account was last said
   to be spent this way; only what came after it can take the statement back
   before [resets_at]. *)
type stated =
  { resets_at : float
  ; noted_at : float
  ; cause : cause
  }

type observed =
  { cause : cause
  ; noted_at : float
  ; rests_until : float
  }

(* Statements that newer evidence can take back one without the other stand
   side by side: of a payment and of a usage window, and a nearer reset stated
   after a farther one. The statement that ends last is first, and it rests
   the scope. *)
type window =
  | Until of stated * stated list
  | Observed of observed

(* A usage read reports the provider's own quota window, so its rest is the
   one a quota refusal without a reset takes. *)
let observed_rest_sec cause =
  let source =
    match cause with
    | Refused source -> source
    | Usage_read -> Provider_quota_refused
  in
  Keeper_runtime_failure_route.path_rest_sec
    ~cap_sec:(Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec ())
    ~retry_class:(Keeper_runtime_failure_route.Hard_quota source)
    ~retry_after_hint:None

let windows : (scope, window) Hashtbl.t = Hashtbl.create 4
let mu = Stdlib.Mutex.create ()

(* A payment the account has answered for no longer rests it, but its
   ordering evidence stays on the interned key for other in-flight
   publishers. Callers hold [mu] across both stores. *)
module Retired = Ephemeron.K1.Make (Scope)
let retired = Retired.create 4
let latest scope =
  match Hashtbl.find_opt windows scope with
  | Some _ as current -> current
  | None -> Retired.find_opt retired scope

let install scope window =
  Retired.remove retired scope;
  Hashtbl.replace windows scope window

let retire scope window =
  Hashtbl.remove windows scope;
  Retired.replace retired scope window

let forget scope =
  Hashtbl.remove windows scope;
  Retired.remove retired scope

let eligible noted boundary =
  Runtime_standing_laws.Publication.eligible
    Runtime_standing_time.lt (Some boundary) noted

(* An observation is two facts with two ends. Its rest ends at a time MASC
   set, and only the rest orders a walk. What it said of the account ends
   when the account answers, so it is kept here past the rest: a view that
   read it from the rest showed an account out of credits as usable from the
   cap until the next call was refused again. A spent read is kept apart from
   the refusals because room found by a later read takes it back with what it
   explained, but no refusal without one. The two kinds of refusal are kept
   apart because room can end one and not the other. Callers hold [mu]. *)
module Unanswered = Ephemeron.K1.Make (Scope)
let payment_refusals : observed Unanswered.t = Unanswered.create 4
let quota_refusals : observed Unanswered.t = Unanswered.create 4
let spent_reads : observed Unanswered.t = Unanswered.create 4
let unanswered = [ payment_refusals; quota_refusals; spent_reads ]

(* The time both are settled through. A refusal reported late, from before
   it, stays settled. [Answers] is a boundary of its own because it also
   decides the rest, which room and an answered small request leave alone. *)
module Settled = Runtime_scope_answers.Make (Scope)

(* Whether [noted_at] is before the end of the stated window [scope] holds. The
   window then explains an undated refusal, which is kept but neither rests the
   scope nor shows: newer evidence can take the window back and leave the
   refusal to stand for itself. *)
let inside_stated scope noted_at =
  match latest scope with
  | Some (Until (first, _)) -> not (eligible noted_at first.resets_at)
  | Some (Observed _) | None -> false

let leave_unanswered scope (observed : observed) =
  let facts =
    match observed.cause with
    | Refused Payment_refused -> payment_refusals
    | Refused Provider_quota_refused -> quota_refusals
    | Usage_read -> spent_reads
  in
  if Settled.after_answer scope observed.noted_at
  then
    match Unanswered.find_opt facts scope with
    | Some held when not (eligible observed.noted_at held.noted_at) -> ()
    | Some _ | None -> Unanswered.replace facts scope observed

let held_unanswered scope =
  List.filter_map (fun facts -> Unanswered.find_opt facts scope) unanswered

let explain_unanswered ~through scope =
  List.iter
    (fun facts ->
       match Unanswered.find_opt facts scope with
       | Some { noted_at; _ } when Float.compare noted_at through <= 0 ->
         Unanswered.remove facts scope
       | Some _ | None -> ())
    unanswered

let settle ~through scope =
  Settled.remember scope through;
  explain_unanswered ~through scope

(* What was noted without a reset by [through] neither rests the scope nor
   shows from now on, also when it arrives later. *)
let explain ~through scope =
  Answers.remember scope through;
  settle ~through scope

(* A stated window that ran to its end explains the undated refusals from
   before it. The boundary is inclusive, the reset is exclusive. *)
let ran_out scope resets_at =
  if Float.is_finite resets_at then explain ~through:(Float.pred resets_at) scope

(* The entry that still rests [scope] at [now]. A read changes nothing: a view
   also asks who answers at a later time, and that question must not end a rest
   that lasts until then. Callers hold [mu]. *)
let live_entry ~scope ~now =
  match Hashtbl.find_opt windows scope with
  | None -> None
  | Some (Until ({ resets_at = ends_at; _ }, _) as window)
  | Some (Observed { rests_until = ends_at; _ } as window) ->
    if Float.compare now ends_at < 0 then Some window else None

(* A usage window is what newer usage speaks of. A payment is not. *)
let of_usage = function
  | Refused Provider_quota_refused | Usage_read -> true
  | Refused Payment_refused -> false

(* The newest evidence that the account serves, by when it was asked for: the
   sending of a call that was answered, and the sending of a usage read that
   found room. What was noted from then on can be newer than the evidence, so
   it stands. What was noted before is taken back, whichever of the two
   arrives first. Callers hold [mu]. *)
module Served = Runtime_scope_answers.Make (Scope)
module Room = Runtime_scope_answers.Make (Scope)

(* Check the original time before taking its predecessor. In particular,
   [Float.pred infinity] is finite and would outrank every later refusal. *)
let served_from scope sent_at =
  if Float.is_finite sent_at then Served.remember scope (Float.pred sent_at)

let taken_back scope (stated : stated) =
  not (Served.after_answer scope stated.noted_at)
  || (of_usage stated.cause && not (Room.after_answer scope stated.noted_at))

let stated_window (statements : stated list) =
  match
    List.stable_sort
      (fun (a : stated) (b : stated) -> Float.compare b.resets_at a.resets_at)
      statements
  with
  | [] -> None
  | first :: rest -> Some (Until (first, rest))

(* Each reset keeps the moment it was stated, so evidence from between two
   statements takes back only the older. A statement is dropped once another
   about the same thing is at least as new and lasts at least as long. *)
let with_statement (stated : stated) held =
  let covers (a : stated) (b : stated) =
    Bool.equal (of_usage a.cause) (of_usage b.cause)
    && Float.compare a.noted_at b.noted_at >= 0
    && Float.compare a.resets_at b.resets_at >= 0
  in
  if List.exists (fun held -> covers held stated) held
  then held
  else stated :: List.filter (fun held -> not (covers stated held)) held

(* Takes back what newer evidence answers, and says whether anything went. *)
let drop_taken_back scope held =
  let kept = List.filter (fun stated -> not (taken_back scope stated)) held in
  let dropped = List.compare_lengths kept held < 0 in
  if dropped then (
    match stated_window kept with
    | Some window -> install scope window
    | None -> forget scope);
  dropped

let note_until ~now ~scope ~cause ~resets_at =
  let stated : stated = { resets_at; noted_at = now; cause } in
  Stdlib.Mutex.protect mu (fun () ->
    if not (taken_back scope stated) then
      match latest scope with
      | Some (Observed { noted_at; _ }) when Float.compare resets_at noted_at <= 0 ->
        ran_out scope resets_at
      | Some (Until (first, rest)) ->
        Option.iter (install scope) (stated_window (with_statement stated (first :: rest)))
      (* A stated reset is more than an observation, so it replaces one. *)
      | Some (Observed _) | None -> install scope (Until (stated, [])));
  Runtime_candidate_backpressure.notify_rest_recorded ()

let note_exhausted_at ~now ~scope ~source ~resets_at =
  note_until ~now ~scope ~cause:(Refused source) ~resets_at

let note_exhausted ~scope ~source ~resets_at =
  (* NDT-OK: callers without a captured result clock report synchronously. *)
  note_exhausted_at ~now:(Unix.gettimeofday ()) ~scope ~source ~resets_at

let note_read_spent_until_at ~now ~scope ~resets_at =
  note_until ~now ~scope ~cause:Usage_read ~resets_at

let note_read_spent_until ~scope ~resets_at =
  note_read_spent_until_at ~now:(Unix.gettimeofday ()) ~scope ~resets_at

(* Lets an observation rest the scope unless something says more. Callers hold
   [mu]. *)
let rest_on_observation scope (observed : observed) =
  let now = observed.noted_at in
  match latest scope, observed.cause with
  | _, _ when not (Answers.after_answer scope now) -> ()
  (* A stated window still ahead says more; do not weaken it. *)
  | Some (Until ({ resets_at; _ }, _)), (Refused _ | Usage_read)
    when not (eligible now resets_at) -> ()
  | Some (Observed { noted_at; _ }), (Refused _ | Usage_read)
    when not (eligible now noted_at) -> ()
  (* A read already answered the question a refusal asks, until its rest
     ends. *)
  | Some (Observed { cause = Usage_read; rests_until; _ }), Refused _
    when not (eligible now rests_until) -> ()
  | Some (Until ({ resets_at; _ }, _)), (Refused _ | Usage_read) ->
    ran_out scope resets_at;
    install scope (Observed observed)
  | (Some (Observed _) | None), (Refused _ | Usage_read) ->
    install scope (Observed observed)

(* Once a stated window is taken back, what it covered stands for itself.
   Callers hold [mu] and have settled what the newer evidence answers. *)
let rest_on_what_is_left scope =
  held_unanswered scope
  |> List.sort (fun (a : observed) (b : observed) -> Float.compare a.noted_at b.noted_at)
  |> List.iter (rest_on_observation scope)

let note_observed_at ~now ~scope cause =
  (* NDT-OK: the wall clock is the default moment an observation is noted,
     not the only admissible one. It dates the rest, and tells whether a
     held entry has passed. A caller that already holds the moment passes it
     in, so a fixture is dated deterministically instead of against the
     instant the test happens to run. A passed entry names no rest, and
     keeping it over this observation would leave the scope looking
     available. *)
  let observed = { cause; noted_at = now; rests_until = now +. observed_rest_sec cause } in
  (* A spent read that arrives after newer usage found room is out of date.
     Room does not explain a refused call ([note_read_room_left_at]). *)
  let out_of_date () =
    match cause with
    | Usage_read -> not (Room.after_answer scope now)
    | Refused _ -> false
  in
  Stdlib.Mutex.protect mu (fun () ->
    if not (out_of_date ()) then (
      (* An expired stated window gives way first, and settles what it
         explained before this observation is kept. *)
      rest_on_observation scope observed;
      leave_unanswered scope observed));
  Runtime_candidate_backpressure.notify_rest_recorded ()

(* Real provider paths keep the wall clock; a caller that already holds the
   moment (a fixture, a replay) passes it in through the [_at] entry points. *)
let note_observed ~scope cause =
  note_observed_at ~now:(Unix.gettimeofday ()) ~scope cause

let note_observed_exhausted ~scope ~source = note_observed ~scope (Refused source)
let note_read_without_reset_at ~now ~scope = note_observed_at ~now ~scope Usage_read
let note_read_without_reset ~scope = note_read_without_reset_at ~now:(Unix.gettimeofday ()) ~scope

let note_observed_exhausted_at ~now ~scope ~source =
  note_observed_at ~now ~scope (Refused source)

(* A provider can open a window before the reset it stated. Room found by a
   read takes back the usage windows stated before the read was asked for. A
   call refused without a reset under such a window then rests the scope for
   its own time, whichever of the three arrived first. Past that time a refusal
   for the quota has nothing more to say, but one for a payment still shows: an
   account out of credits can have room in every usage window.

   A spent read without a reset is taken back with the calls refused until its
   rest ended, which it explains. A call refused after that rest asked again,
   and this read may be the one it prompted. *)
let record_room_left ~asked_at ~scope =
  let before_it noted_at = Float.compare noted_at asked_at < 0 in
  Stdlib.Mutex.protect mu (fun () ->
    Room.remember scope (Float.pred asked_at);
    let ended =
      match live_entry ~scope ~now:asked_at with
      | Some (Until (first, rest)) -> drop_taken_back scope (first :: rest)
      | Some (Observed { cause = Usage_read; noted_at; _ }) when before_it noted_at ->
        forget scope;
        true
      | Some (Observed { cause = Refused _ | Usage_read; _ }) | None -> false
    in
    (match Unanswered.find_opt spent_reads scope with
     | Some { noted_at; rests_until; _ } when before_it noted_at ->
       explain ~through:(Float.min asked_at (Float.pred rests_until)) scope
     | Some _ | None -> ());
    if ended then (
      rest_on_what_is_left scope;
      match Unanswered.find_opt quota_refusals scope with
      | Some { noted_at; _ } when before_it noted_at ->
        Unanswered.remove quota_refusals scope
      | Some _ | None -> ()));
  Runtime_candidate_backpressure.notify_rest_recorded ()

let note_read_room_left_at ~asked_at ~scope =
  if Float.is_finite asked_at then record_room_left ~asked_at ~scope

let rests_on_usage ~scope ~now =
  Stdlib.Mutex.protect mu (fun () ->
    match live_entry ~scope ~now with
    | Some (Until (first, rest)) ->
      List.exists
        (fun (stated : stated) ->
           of_usage stated.cause && Float.compare now stated.resets_at < 0)
        (first :: rest)
    | Some (Observed { cause = Usage_read; _ }) -> true
    | Some (Observed { cause = Refused _; _ }) | None -> false)

(* Callers hold [mu]. *)
let succeeded_at ~answered_at scope =
  explain ~through:answered_at scope;
  match latest scope with
  (* A call that got through without saying when it was sent clears an
     observation only. It may be older than the time a window stated. *)
  | Some (Observed { noted_at; _ }) when Float.compare answered_at noted_at < 0 -> ()
  | Some (Observed _) -> forget scope
  | Some (Until _) | None -> ()

let note_succeeded_at ~answered_at ~scope =
  Stdlib.Mutex.protect mu (fun () -> succeeded_at ~answered_at scope);
  Runtime_candidate_backpressure.notify_rest_recorded ()

let note_succeeded ~scope = note_succeeded_at ~answered_at:Float.infinity ~scope

let note_answered_at ~started_at ~answered_at ~scope =
  Stdlib.Mutex.protect mu (fun () ->
    (* The account served a call sent after it was said to be spent. Claude
       Code and Codex report their windows during a turn, so a call sent
       before that says nothing of what the account does now. *)
    served_from scope started_at;
    let ended =
      match live_entry ~scope ~now:answered_at with
      | Some (Until (first, rest)) -> drop_taken_back scope (first :: rest)
      | Some (Observed _) | None -> false
    in
    succeeded_at ~answered_at scope;
    if ended then rest_on_what_is_left scope);
  Runtime_candidate_backpressure.notify_rest_recorded ()

type payment_observation = scope * window

let observed_payment ~scope ~now =
  Stdlib.Mutex.protect mu (fun () ->
    match live_entry ~scope ~now with
    | Some (Observed { cause = Refused Payment_refused; _ } as entry) ->
      Some (scope, entry)
    | Some (Observed { cause = Refused Provider_quota_refused | Usage_read; _ })
    | Some (Until _) | None -> None)

let payment_answered (scope, observed) =
  (* A sibling may have recorded another refusal, even of the same kind,
     while the request was on the wire. Each write installs a fresh entry. *)
  let cleared =
    Stdlib.Mutex.protect mu (fun () ->
      match Hashtbl.find_opt windows scope with
      | Some current when current == observed ->
        retire scope current;
        true
      | Some _ | None -> false)
  in
  if cleared then Runtime_candidate_backpressure.notify_rest_recorded ()

let note_small_request_answered ~sent_at ~scope =
  Stdlib.Mutex.protect mu (fun () -> settle ~through:sent_at scope);
  Runtime_candidate_backpressure.notify_rest_recorded ()

(* Take the immutable entry under the mutex. Project it outside the lock
   without allocating an intermediate [spent] record. *)
let live ~scope ~now = Stdlib.Mutex.protect mu (fun () -> live_entry ~scope ~now)

let active_until ~scope ~now =
  match live ~scope ~now with
  | None | Some (Observed _) -> None
  | Some (Until ({ resets_at; _ }, _)) -> Some resets_at

type rest =
  | Reset_stated of float
  | Observed_until of float

type spent =
  { cause : cause
  ; rest : rest
  }

let project_window project = function
  | Until ({ resets_at; cause; _ }, _) -> project cause (Reset_stated resets_at)
  | Observed { rests_until; cause; _ } -> project cause (Observed_until rests_until)

let project_live ~scope ~now project = Option.map (project_window project) (live ~scope ~now)
let spent_of cause rest = { cause; rest }
let spent ~scope ~now = project_live ~scope ~now spent_of
let rest ~scope ~now = project_live ~scope ~now (fun _ rest -> rest)

type reading =
  { spent : spent option
  ; unanswered : (cause * float) list
  }

let read ~scope ~now =
  let entry, left =
    Stdlib.Mutex.protect mu (fun () ->
      ( live_entry ~scope ~now
      , List.filter
          (fun (observed : observed) -> not (inside_stated scope observed.noted_at))
          (held_unanswered scope) ))
  in
  { spent = Option.map (project_window spent_of) entry
  ; unanswered = List.map (fun (observed : observed) -> observed.cause, observed.noted_at) left
  }

let standing_cause = function
  | Refused Payment_refused -> Runtime_standing_laws.Scope_payment
  | Refused Provider_quota_refused | Usage_read -> Runtime_standing_laws.Scope_window

let standing_of cause rest =
  let module L = Runtime_standing_laws in
  let sr_until, sr_by =
    match rest with
    | Reset_stated at -> at, L.By_provider
    | Observed_until at -> at, L.By_masc
  in
  { L.sr_until; sr_by; sr_cause = standing_cause cause }

let standing_rest { cause; rest } = standing_of cause rest
let standing_at ~now ~scope = project_live ~scope ~now standing_of

(* Whether ordering should hold this scope back at [now]: a stated window or
   an observation whose rest has not passed. *)
let is_exhausted ~scope ~now =
  Option.is_some (live ~scope ~now)

let cause_to_wire_name = function
  | Refused Payment_refused -> "payment_refused"
  | Refused Provider_quota_refused -> "provider_quota_refused"
  | Usage_read -> "usage_read"

type answered_rest =
  | Stated_reset_ahead
  | Read_found_no_reset

(* What a provider answer already says about [scope]'s rest, as a usage read
   asks it: a stated reset still ahead, or a read that found the window spent
   with no reset. A refusal's own observation is no answer. *)
let answered_rest ~scope ~now =
  Stdlib.Mutex.protect mu (fun () ->
    match live_entry ~scope ~now with
    | None | Some (Observed { cause = Refused _; _ }) -> None
    | Some (Observed { cause = Usage_read; _ }) -> Some Read_found_no_reset
    | Some (Until _) -> Some Stated_reset_ahead)

let scope_to_string = function
  | Provider_row row -> "provider:" ^ row
  | Credential_env name -> "env:" ^ name
  | Credential_file path -> "file:" ^ path
  | Official_client_home (client, home) ->
    "official:" ^ official_client_name client ^ ":home:" ^ home
  | Person_api_key account -> "person-api:" ^ Authz_types.Provider_account_id.to_string account

(* Preserve the IDs already persisted by provider Usage history. These name
   credential locations, not the provider accounts whose secrets occupy them;
   only a person's API key scope names an account, and the history never
   holds one. *)
let scope_id scope = Digest.to_hex (Digest.string (scope_to_string scope))

let official_client_home = function
  | Official_client_home (_client, home) -> Some home
  | Provider_row _ | Credential_env _ | Credential_file _ | Person_api_key _ -> None
;;

let sign_in_in_mac_keychain = function
  | Official_client_home (client, (_ : string)) ->
    (match client with
     (* Antigravity also gets a copy of its sign-in file when there is one.
        Which of the two it reads first is not established. *)
     | Claude_code_client | Acp_client (Mistral_vibe | Antigravity | Muse_code) -> true
     (* Codex reads [auth.json] in its home, Kimi Code the [credentials] and
        [oauth] folders in its own, and Grok Build its sign-in file. *)
     | Codex_client | Acp_client (Kimi_code | Grok_build) -> false)
  | Provider_row _ | Credential_env _ | Credential_file _ | Person_api_key _ -> false
;;

type source =
  | Source_provider_row of string
  | Source_env of string
  | Source_file of string
  | Source_official_client_home of { client : string; home : string }

type owner =
  | Credential_at of source
  | Person_api_key_of of Authz_types.Provider_account_id.t

let owner = function
  | Provider_row row -> Credential_at (Source_provider_row row)
  | Credential_env name -> Credential_at (Source_env name)
  | Credential_file path -> Credential_at (Source_file path)
  | Official_client_home (client, home) ->
    Credential_at (Source_official_client_home { client = official_client_name client; home })
  | Person_api_key account -> Person_api_key_of account
;;

let scope_of_person_api_key account = intern (Person_api_key account)

let official_client_scope ~client official_client account_home =
  let selected =
    match account_home with
    | Some path -> Runtime_account_home.of_string path
    | None ->
      (match
         Env_config_core.raw_value_opt (Runtime_official_account.directory_variable official_client)
       with
       | Some path when path <> "" -> Runtime_account_home.of_inherited path
       | Some _ | None ->
         (match Env_config_core.raw_value_opt "HOME" with
          | Some path ->
            Runtime_account_home.of_string
              (Filename.concat path (Runtime_official_account.default_directory official_client))
          | None -> Error "HOME is absent"))
  in
  match selected with
  | Ok path -> intern (Official_client_home (client, path))
  | Error _ ->
    invalid_arg ("official client " ^ official_client_name client ^ " has no absolute account home")
;;

let scope_of_claude_code_home =
  official_client_scope ~client:Claude_code_client Runtime_official_account.Claude_code
;;

let scope_of_codex_home =
  official_client_scope ~client:Codex_client Runtime_official_account.Codex
;;

let scope_of_acp_client ~driver ~strip_env =
  let client = Acp_client driver in
  (* The folder a host started now would read its sign-in from. *)
  let operator_folder acp_client =
    let env = Runtime_acp_host_command.official_client_environment ~driver ~extra_strip_env:strip_env in
    Result.to_option (Runtime_acp_home.folder ~env acp_client)
  in
  let home_opt =
    match driver with
    | Runtime_acp_driver.Mistral_vibe -> operator_folder Runtime_acp_home.Mistral_vibe
    | Runtime_acp_driver.Kimi_code -> operator_folder Runtime_acp_home.Kimi_code
    | Runtime_acp_driver.Antigravity ->
      Option.map
        (fun home -> Filename.concat home ".gemini/antigravity-cli")
        (Env_config_core.raw_value_opt "HOME")
    (* A host of these two finds its sign-in from the server's own
       environment: the one it starts with has the GROK_ names stripped. *)
    | Runtime_acp_driver.Muse_code ->
      Result.to_option (Runtime_muse_home.operator_settings_folder ~env:(Unix.environment ()))
    | Runtime_acp_driver.Grok_build ->
      Runtime_acp_host_command.operator_grok_auth_path ~env:(Unix.environment ())
      |> Result.map Filename.dirname
      |> Result.to_option
  in
  match Option.bind home_opt (fun p -> Result.to_option (Runtime_account_home.of_string p)) with
  | Some home -> intern (Official_client_home (client, home))
  | None -> intern (Provider_row (official_client_name client))
;;

let scope_of_provider_row ~provider_id = intern (Provider_row ("acp:" ^ provider_id))

let scope_of_key_file path = intern (Credential_file path)

let scope_of_credential ~provider_id (credential : Runtime_schema.credential option) =
  match credential with
  | Some (Runtime_schema.Env key) -> intern (Credential_env key)
  | Some (Runtime_schema.File path) -> scope_of_key_file path
  (* The inline carrier is the secret itself, so it cannot name a shared
     account without leaking; the row id is the narrowest honest scope. *)
  | Some (Runtime_schema.Inline _) | None -> intern (Provider_row provider_id)

let reset_for_testing () =
  Stdlib.Mutex.protect mu (fun () ->
    Hashtbl.reset windows;
    Retired.reset retired;
    List.iter Unanswered.reset unanswered;
    Settled.reset ();
    Served.reset ();
    Room.reset ();
    Answers.reset ())
