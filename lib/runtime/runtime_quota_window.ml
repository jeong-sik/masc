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

type observed =
  { cause : cause
  ; noted_at : float
  ; rests_until : float
  }

type window =
  | Until of
      { resets_at : float
      ; cause : cause
      }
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
   cap until the next call was refused again. A refused call and a usage read
   are kept apart because room found by a later read takes back a spent read
   and the refusals it explained, but no refusal without one. Callers hold
   [mu]. *)
module Unanswered = Ephemeron.K1.Make (Scope)
let refused_calls : observed Unanswered.t = Unanswered.create 4
let spent_reads : observed Unanswered.t = Unanswered.create 4
let unanswered = [ refused_calls; spent_reads ]

(* The time both are settled through. A refusal reported late, from before
   it, stays settled. [Answers] is a boundary of its own because it also
   decides the rest, which room and an answered small request leave alone. *)
module Settled = Runtime_scope_answers.Make (Scope)

let leave_unanswered scope (observed : observed) =
  let facts =
    match observed.cause with
    | Refused _ -> refused_calls
    | Usage_read -> spent_reads
  in
  if Settled.after_answer scope observed.noted_at then
    match Unanswered.find_opt facts scope with
    | Some held when not (eligible observed.noted_at held.noted_at) -> ()
    | Some _ | None -> Unanswered.replace facts scope observed

let settle ~through scope =
  Settled.remember scope through;
  List.iter
    (fun facts ->
       match Unanswered.find_opt facts scope with
       | Some { noted_at; _ } when Float.compare noted_at through <= 0 ->
         Unanswered.remove facts scope
       | Some _ | None -> ())
    unanswered

(* When a usage read last found room: a spent read from before it can still
   come from another process. *)
module Rooms = Runtime_scope_answers.Make (Scope)

(* A spent read explains the calls refused until its rest ended, and room
   takes back both. A call refused after that rest asked again, and this read
   may be the one it prompted, so room does not explain it: an account out of
   credits can have room in every usage window. The rest keeps its end, so no
   walk order moves here. *)
let settle_by_room scope =
  match Unanswered.find_opt spent_reads scope, Rooms.last scope with
  | Some { noted_at; rests_until; _ }, Some room when Float.compare noted_at room < 0 ->
    settle ~through:(Float.min room (Float.pred rests_until)) scope
  | Some _, (Some _ | None) | None, (Some _ | None) -> ()

(* Callers of the [take_] functions hold [mu]. *)
let take_until ~scope ~cause ~resets_at =
  if Float.is_finite resets_at then settle ~through:(Float.pred resets_at) scope;
  match latest scope with
  | Some (Until { resets_at = existing; cause = _ })
    when Float.compare existing resets_at >= 0 -> ()
  | Some (Observed { noted_at; _ }) when Float.compare resets_at noted_at <= 0 -> ()
  (* A stated reset is more than an observation, so it replaces one. *)
  | Some (Until _) | Some (Observed _) | None ->
    (* Undated observations from before the reset stay rejected after it.
       The answer boundary is inclusive, the reset is exclusive. *)
    if Float.is_finite resets_at then Answers.remember scope (Float.pred resets_at);
    install scope (Until { resets_at; cause })
;;

(* [rests_until] is the noting process's: a second one can have another cap. *)
let take_observed ~scope ({ cause; noted_at = now; rests_until = _ } as observed : observed) =
  leave_unanswered scope observed;
  settle_by_room scope;
  match latest scope, cause with
  | _, _ when not (Answers.after_answer scope now) -> ()
  (* A stated window still ahead says more; do not weaken it. *)
  | Some (Until { resets_at; cause = _ }), (Refused _ | Usage_read)
    when not (eligible now resets_at) -> ()
  (* A refusal from inside the rest of a read that comes late. *)
  | Some (Observed { cause = Refused _; noted_at; _ }), Usage_read
    when eligible noted_at now && not (eligible noted_at observed.rests_until) ->
    install scope (Observed observed)
  | Some (Observed { noted_at; _ }), (Refused _ | Usage_read)
    when not (eligible now noted_at) -> ()
  (* A read already answered the question a refusal asks, until its rest
     ends. *)
  | Some (Observed { cause = Usage_read; rests_until; _ }), Refused _
    when not (eligible now rests_until) -> ()
  | (Some (Until _) | Some (Observed _) | None), (Refused _ | Usage_read) ->
    install scope (Observed observed)
;;

let take_room_left ~now ~scope =
  Rooms.remember scope now;
  settle_by_room scope
;;

let take_succeeded ~answered_at ~scope =
  Answers.remember scope answered_at;
  settle ~through:answered_at scope;
  match latest scope with
  (* Only an observation is cleared by a call getting through. A stated
     window is the provider's own answer about a time, and one success
     inside it does not make it untrue. *)
  | Some (Observed { noted_at; _ }) when Float.compare answered_at noted_at < 0 -> ()
  | Some (Observed _) -> forget scope
  | Some (Until _) | None -> ()
;;

(* The entry that still rests [scope] at [now]. A read changes nothing: a view
   also asks who answers at a later time, and that question must not end a rest
   that lasts until then. Callers hold [mu]. *)
let live_entry ~scope ~now =
  match Hashtbl.find_opt windows scope with
  | None -> None
  | Some (Until { resets_at; cause = _ } as window)
  | Some (Observed { rests_until = resets_at; _ } as window) ->
    if Float.compare now resets_at < 0 then Some window else None

type payment_observation = scope * window

let observed_payment ~scope ~now =
  Stdlib.Mutex.protect mu (fun () ->
    match live_entry ~scope ~now with
    | Some (Observed { cause = Refused Payment_refused; _ } as entry) ->
      Some (scope, entry)
    | Some (Observed { cause = Refused Provider_quota_refused | Usage_read; _ })
    | Some (Until _) | None -> None)

(* Callers hold [mu]. *)
let answer_payment ~scope is_the_one =
  match Hashtbl.find_opt windows scope with
  | Some current when is_the_one current ->
    retire scope current;
    true
  | Some _ | None -> false
;;

type noted =
  | Spent_until of
      { resets_at : float
      ; cause : cause
      }
  | Spent of observed
  | Room_left of float
  | Succeeded of float
  | Payment_answered of observed
  | Small_request_answered of float

let take ~scope = function
  | Spent_until { resets_at; cause } -> take_until ~scope ~cause ~resets_at
  | Spent observed -> take_observed ~scope observed
  | Room_left now -> take_room_left ~now ~scope
  | Succeeded answered_at -> take_succeeded ~answered_at ~scope
  | Payment_answered observed ->
    (* Told by another process, whose entry is the one that says the same. *)
    ignore
      (answer_payment ~scope (function
         | Observed current -> current = observed
         | Until _ -> false)
       : bool)
  | Small_request_answered sent_at -> settle ~through:sent_at scope

(* What rests or refuses the account, without the times it answered at.
   Callers hold [mu]. *)
let against scope =
  ( Hashtbl.find_opt windows scope
  , List.map (fun facts -> Unanswered.find_opt facts scope) unanswered )
;;

let apply ~scope noted =
  let scope = intern scope in
  let changed =
    Stdlib.Mutex.protect mu (fun () ->
      let before = against scope in
      take ~scope noted;
      against scope <> before)
  in
  Runtime_candidate_backpressure.notify_rest_recorded ();
  changed
;;

type held =
  { entry : window option
  ; paid : observed option
  ; refused_call : observed option
  ; spent_read : observed option
  ; answered_at : float option
  ; settled_at : float option
  ; room_at : float option
  }

let nothing_held =
  { entry = None
  ; paid = None
  ; refused_call = None
  ; spent_read = None
  ; answered_at = None
  ; settled_at = None
  ; room_at = None
  }

(* Callers of the three below hold [mu]. *)
let held_now scope =
  { entry = Hashtbl.find_opt windows scope
  ; paid =
      (match Retired.find_opt retired scope with
       | Some (Observed observed) -> Some observed
       | Some (Until _) | None -> None)
  ; refused_call = Unanswered.find_opt refused_calls scope
  ; spent_read = Unanswered.find_opt spent_reads scope
  ; answered_at = Answers.last scope
  ; settled_at = Settled.last scope
  ; room_at = Rooms.last scope
  }
;;

let hold scope { entry; paid; refused_call; spent_read; answered_at; settled_at; room_at } =
  (match Hashtbl.find_opt windows scope, entry with
   (* A payment on the wire asks for the very entry it was sent on. *)
   | Some now, Some entry when now = entry -> Retired.remove retired scope
   | (Some _ | None), Some entry -> install scope entry
   | (Some _ | None), None -> forget scope);
  Option.iter (fun observed -> Retired.replace retired scope (Observed observed)) paid;
  let put facts = function
    | Some observed -> Unanswered.replace facts scope observed
    | None -> Unanswered.remove facts scope
  in
  put refused_calls refused_call;
  put spent_reads spent_read;
  Answers.forget scope;
  Settled.forget scope;
  Rooms.forget scope;
  Option.iter (Answers.remember scope) answered_at;
  Option.iter (Settled.remember scope) settled_at;
  Option.iter (Rooms.remember scope) room_at
;;

(* In an order that [take] can add to any state: what was answered, the
   observations no answer has settled, then the entry that decides the rest. *)
let notes_in { entry; paid; refused_call; spent_read; answered_at; settled_at; room_at } =
  let unanswered =
    List.filter_map Fun.id [ refused_call; spent_read ]
    |> List.sort (fun (a : observed) (b : observed) -> Float.compare a.noted_at b.noted_at)
    |> List.map (fun observed -> Spent observed)
  in
  let entry =
    match entry, paid with
    | Some (Until { resets_at; cause }), _ -> [ Spent_until { resets_at; cause } ]
    | Some (Observed observed), _ -> [ Spent observed ]
    | None, Some observed -> [ Spent observed; Payment_answered observed ]
    | None, None -> []
  in
  List.filter_map Fun.id
    [ Option.map (fun at -> Succeeded at) answered_at
    ; Option.map (fun at -> Small_request_answered at) settled_at
    ; Option.map (fun at -> Room_left at) room_at
    ]
  @ unanswered
  @ entry
;;

let held_of ~scope = Stdlib.Mutex.protect mu (fun () -> held_now scope)

let adopt ~scope held =
  let scope = intern scope in
  Stdlib.Mutex.protect mu (fun () -> hold scope held);
  Runtime_candidate_backpressure.notify_rest_recorded ()
;;

let join ~scope held =
  let scope = intern scope in
  let changed =
    Stdlib.Mutex.protect mu (fun () ->
      let before = against scope in
      if held_now scope = nothing_held
      then hold scope held
      else List.iter (take ~scope) (notes_in held);
      against scope <> before)
  in
  Runtime_candidate_backpressure.notify_rest_recorded ();
  changed
;;

let observer : (scope -> noted -> changed:bool -> unit) Atomic.t =
  Atomic.make (fun _ _ ~changed:_ -> ())
let observe_notes tell = Atomic.set observer tell

let note ~scope noted =
  let changed = apply ~scope noted in
  (Atomic.get observer) scope noted ~changed

let note_exhausted ~scope ~source ~resets_at =
  note ~scope (Spent_until { resets_at; cause = Refused source })

let note_read_spent_until ~scope ~resets_at =
  note ~scope (Spent_until { resets_at; cause = Usage_read })

(* NDT-OK: the wall clock is the default moment an observation is noted, not
   the only admissible one. It dates the rest, and tells whether a held entry
   has passed. A caller that already holds the moment passes it in through the
   [_at] entry points, so a fixture is dated deterministically instead of
   against the instant the test happens to run. *)
let note_observed_at ~now ~scope cause =
  note ~scope (Spent { cause; noted_at = now; rests_until = now +. observed_rest_sec cause })

let note_observed_exhausted_at ~now ~scope ~source =
  note_observed_at ~now ~scope (Refused source)

let note_observed_exhausted ~scope ~source =
  note_observed_exhausted_at ~now:(Unix.gettimeofday ()) ~scope ~source

let note_read_without_reset_at ~now ~scope = note_observed_at ~now ~scope Usage_read
let note_read_without_reset ~scope = note_read_without_reset_at ~now:(Unix.gettimeofday ()) ~scope
let note_read_room_left_at ~now ~scope = note ~scope (Room_left now)
let note_succeeded_at ~answered_at ~scope = note ~scope (Succeeded answered_at)
let note_succeeded ~scope = note_succeeded_at ~answered_at:Float.infinity ~scope
let note_small_request_answered ~sent_at ~scope = note ~scope (Small_request_answered sent_at)

let payment_answered (scope, observed) =
  (* A sibling may have recorded another refusal, even of the same kind,
     while the request was on the wire. Each write installs a fresh entry. *)
  match observed with
  | Until _ -> ()
  | Observed entry ->
    if Stdlib.Mutex.protect mu (fun () ->
         answer_payment ~scope (fun current -> current == observed))
    then (
      Runtime_candidate_backpressure.notify_rest_recorded ();
      (Atomic.get observer) scope (Payment_answered entry) ~changed:true)

let standing_scopes () =
  Stdlib.Mutex.protect mu (fun () -> List.of_seq (Hashtbl.to_seq_keys windows))

(* Take the immutable entry under the mutex. Project it outside the lock
   without allocating an intermediate [spent] record. *)
let live ~scope ~now = Stdlib.Mutex.protect mu (fun () -> live_entry ~scope ~now)

let active_until ~scope ~now =
  match live ~scope ~now with
  | None | Some (Observed _) -> None
  | Some (Until { resets_at; cause = _ }) -> Some resets_at

type rest =
  | Reset_stated of float
  | Observed_until of float

type spent =
  { cause : cause
  ; rest : rest
  }

let project_window project = function
  | Until { resets_at; cause } -> project cause (Reset_stated resets_at)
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
      , List.filter_map (fun facts -> Unanswered.find_opt facts scope) unanswered ))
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

let official_client_of_name name =
  let same client = String.equal name (official_client_name client) in
  Claude_code_client
  :: Codex_client
  :: List.map (fun driver -> Acp_client driver) Runtime_acp_driver.all_drivers
  |> List.find_opt same
;;

let scope_of_owner = function
  | Credential_at (Source_provider_row row) -> Ok (intern (Provider_row row))
  | Credential_at (Source_env name) -> Ok (intern (Credential_env name))
  | Credential_at (Source_file path) -> Ok (intern (Credential_file path))
  | Credential_at (Source_official_client_home { client; home }) ->
    (match official_client_of_name client with
     | Some client -> Ok (intern (Official_client_home (client, home)))
     | None -> Error (Printf.sprintf "%S names no official client" client))
  | Person_api_key_of account -> Ok (intern (Person_api_key account))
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
    Rooms.reset ();
    Answers.reset ())
