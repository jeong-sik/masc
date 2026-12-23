open Keeper_internal_error

(* Quota demotion must never promote a candidate the runtime table cannot
   resolve (for example one removed by a runtime.toml reload while a deferred
   suffix was frozen): a missing id at the head fails the attempt with a
   non-rotating error before resolvable alternatives are tried. Order is
   therefore resolvable-active, then resolvable-exhausted, then unresolvable —
   declared relative order preserved within each class (PR #28219 review). *)
(* Who a walk runs for. A fleet Keeper's turn comes back every cycle, so the
   failures it sees name the Keeper as their recorder. A one-shot walk (a
   completion review) never walks again: a mark naming it would have no one to
   retry it, so it records no failed-attempt mark (timeout, 5xx, 529, network).
   Its 429 and 402 evidence is recorded as any walk's, and an answer it
   receives clears the candidate's evidence (RFC-0458 §3.4 rule 5). An
   official CLI starts for a fleet turn as a turn of that operator Keeper,
   and for a one-shot walk as an operator call (plan D2-5). *)
type fleet_turn = { keeper_name : string }

type person_turn =
  { owner : Authz_types.User_id.t
  ; keeper_id : Authz_types.Keeper_id.t
  ; engine_name : string
  ; channel : Authz_types.Channel.t
  ; stored_scope : Authz_types.Authorization_scope.t
  ; pat : Authz_types.Pat_binding.t
  }

(* A person's Keeper turn that a Slack guest of its owner opened (RFC
   connector-requests-and-human-approval §3.4). It is that Keeper's
   turn in every way but three: it asks for its accounts as the guest's turn,
   a reading it makes asks the same way, and its principal is nobody. *)
type person_guest_turn =
  { owner : Authz_types.User_id.t
  ; keeper_id : Authz_types.Keeper_id.t
  ; engine_name : string
  }

type fork_owner = fleet_turn

let fork_owner ~keeper_name : fork_owner = { keeper_name }

(* The walk a patch declares, run once for one event. [host] is the
   operator Keeper whose persona, lane and accounts the walk borrows; the
   walk itself runs under a throwaway name. *)
type patch_walk_owner =
  { patch_id : string
  ; walk_id : Patchbay_first_class.slug
  ; host : string
  }

let patch_walk_owner ~patch_id ~walk_id ~host = { patch_id; walk_id; host }

type walk_owner =
  | Fleet_keeper_turn of fleet_turn
  | Person_keeper_turn of person_turn
  | Person_keeper_guest_turn of person_guest_turn
  | Fork_walk of fork_owner
  | Patch_walk of patch_walk_owner
  | One_shot_walk

let account_refused = Keeper_turn_account.account_refused

(* Whose walk is ordering the lane. A failed attempt holds until its candidate
   answers, and while a sibling answers the candidate is never dispatched to
   answer; the lane stayed on its fallback until restart (#38174). So in the
   fresh walk of the Keeper that recorded a failure, its own marks keep their
   declared place: its next cycle dispatches the first of them again (normally
   the head), which renews or clears the mark. In every other walk -- another
   Keeper's, a one-shot walk, the retry of the failed turn, a rotation inside
   a walk -- every mark sends its candidate back (RFC-0458 §3.4, 2026-09-23). *)
type walk_start = Runtime_candidate_standing.walk_start =
  | Fresh_walk_by of Runtime_candidate_backpressure.recorder
  | Every_mark_demotes

let fresh_walk_of = function
  | Fleet_keeper_turn { keeper_name } ->
    Fresh_walk_by (Runtime_candidate_backpressure.keeper_recorder ~keeper_name)
  | Person_keeper_turn { engine_name; _ }
  | Person_keeper_guest_turn { engine_name; owner = _; keeper_id = _ } ->
    Fresh_walk_by (Runtime_candidate_backpressure.keeper_recorder ~keeper_name:engine_name)
  | Fork_walk _ | Patch_walk _ | One_shot_walk -> Every_mark_demotes

let keeper_name_of_walk_start = function
  | Fresh_walk_by recorder ->
    Some (Runtime_candidate_backpressure.recorder_keeper_name recorder)
  | Every_mark_demotes -> None

let keeper_name_of_walk_owner = function
  | Fleet_keeper_turn { keeper_name } -> Some keeper_name
  | Person_keeper_turn { engine_name; _ }
  | Person_keeper_guest_turn { engine_name; owner = _; keeper_id = _ } -> Some engine_name
  | Fork_walk { keeper_name } -> Some keeper_name
  | Patch_walk { host; patch_id = _; walk_id = _ } -> Some host
  | One_shot_walk -> None

let delivers_masc_tools walk_owner masc_tools =
  match walk_owner with
  | Fork_walk _ -> false
  (* A person's Keeper reads the Board, and only for a request that may read
     state itself: a token without [read_state] cannot read it through the
     Keeper. Tools built from any wider set are dropped whole. *)
  | Person_keeper_turn { stored_scope; _ } ->
    (match masc_tools with
     | Keeper_masc_tools.Board_reads ->
       Authz_types.Effect_scope.mem
         Authz_types.Effect.Read_state
         stored_scope.Authz_types.Authorization_scope.allowed_effects
     | Keeper_masc_tools.Full | Keeper_masc_tools.No_tools -> false)
  (* A guest brings no scope that could hold [read_state], so the owner's
     Board is not read for them. *)
  | Person_keeper_guest_turn _ -> false
  (* A patch walk's tools are the closures [run_patch_walk] builds from its
     walk's declaration, the only way a [Patch_walk] owner is made. *)
  | Fleet_keeper_turn _ | Patch_walk _ | One_shot_walk -> Keeper_masc_tools.any masc_tools
;;

let account_request walk_owner ~runtime_id =
  match walk_owner with
  | Fleet_keeper_turn { keeper_name } ->
    (* A lane runs the Keepers that the TOMLs of the installation name: the
       operator's, not a person's of the authorization log. *)
    Runtime_account_access.Operator_keeper_turn { keeper_name; runtime_id = Some runtime_id }
  | Person_keeper_turn { owner; keeper_id; channel; stored_scope; pat; engine_name = _ } ->
    Runtime_account_access.Keeper_turn
      { owner; keeper_id; channel; stored_scope; pat; runtime_id }
  | Person_keeper_guest_turn { owner; keeper_id; engine_name = _ } ->
    Runtime_account_access.Guest_turn { owner; keeper_id; runtime_id }
  | Fork_walk { keeper_name } ->
    Runtime_account_access.Operator_keeper_turn { keeper_name; runtime_id = Some runtime_id }
  (* A patch walk asks for its accounts as its host's turn would, never by
     the throwaway name it runs under. *)
  | Patch_walk { host; patch_id = _; walk_id = _ } ->
    Runtime_account_access.Operator_keeper_turn { keeper_name = host; runtime_id = Some runtime_id }
  | One_shot_walk -> Runtime_account_access.Operator_call

(* A fork's client process takes a seat of its account, as an exact lane's
   client does, so the account's declared number bounds how many forks run
   at once. Turns and other walks do not take one. *)
let with_walk_seat walk_owner ~runtime ~has_remaining_candidates ~on_busy f =
  match walk_owner with
  | Fork_walk _ ->
    Keeper_turn_account.with_account_seat ~has_remaining_candidates ~runtime ~on_busy f
  | Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | Patch_walk _
  | One_shot_walk -> f ()

(* Only an operator Keeper's own turn goes on into the spare lane. A person's
   Keeper runs only on its owner's runtimes, a fork walk and a patch walk are
   walks of their own that record no failed attempt, and a one-shot walk
   belongs to no Keeper
   (RFC a-stuck-keeper-spills-to-a-spare-lane-and-the-operator-is-told). *)
let spill_of_walk_owner = function
  | Fleet_keeper_turn _ -> Runtime.Operator_keeper_spill
  | Person_keeper_turn _ | Person_keeper_guest_turn _ | Fork_walk _ | Patch_walk _
  | One_shot_walk ->
    Runtime.Own_assignment_only

(* The request of a reading the walk makes on no Runtime, such as an
   attachment it transcribes: a Keeper's turn asks as that Keeper, a fork or
   patch walk as its host, and a one-shot walk as the operator, as the walk
   itself does. A guest's turn of a person's Keeper names the turn's
   Runtime; the access refuses it every client of the host, whichever
   Runtime it names. *)
let reading_account_request walk_owner ~keeper_name ~runtime_id =
  match walk_owner with
  | Fleet_keeper_turn _ | Person_keeper_turn _ ->
    Runtime_account_access.keeper_tool_request ~keeper_name
  | Person_keeper_guest_turn { owner; keeper_id; engine_name = _ } ->
    Runtime_account_access.Guest_turn { owner; keeper_id; runtime_id }
  | Fork_walk { keeper_name = host_keeper_name }
  | Patch_walk { host = host_keeper_name; patch_id = _; walk_id = _ } ->
    Runtime_account_access.keeper_tool_request ~keeper_name:host_keeper_name
  | One_shot_walk -> Runtime_account_access.Operator_call

(* An isolated walk never joins a Keeper's request history or borrows an
   unrelated account. Conversely, a snapshot or a patch walk's event cannot
   select a tool-bearing Keeper turn or a completion review. The patch walk's
   input is written qualified: [Patch_walk] alone names the walk owner. *)
let walk_input_pairing walk_owner (input_source : Keeper_request_source.t) =
  let refused detail =
    Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig { field = "input_source"; detail }))
  in
  match walk_owner, input_source with
  | Fork_walk _, Sessionless Fork_snapshot
  | Patch_walk _, Keeper_request_source.(Sessionless Patch_walk) -> Ok ()
  | Fork_walk _,
    Keeper_request_source.(Keeper_history _ | Sessionless (Completion_review | Patch_walk)) ->
    refused "A fork takes only its private snapshot"
  | Patch_walk _,
    Keeper_request_source.(Keeper_history _ | Sessionless (Fork_snapshot | Completion_review)) ->
    refused "A patch walk takes only the event its cable plugged in"
  | (Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | One_shot_walk),
    Sessionless Fork_snapshot ->
    refused "Only a fork takes its private snapshot"
  | (Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | One_shot_walk),
    Keeper_request_source.(Sessionless Patch_walk) ->
    refused "Only a patch walk takes a patch walk's event"
  | (Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | One_shot_walk),
    (Keeper_history _ | Sessionless Completion_review) -> Ok ()
;;
