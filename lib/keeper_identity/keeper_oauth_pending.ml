(** See keeper_oauth_pending.mli for why this is in memory and why nothing
    sweeps it. *)

type in_flight = {
  pending : Keeper_oauth_flow.pending;
  discovered : Keeper_oauth_discovery.t;
  client : Keeper_oauth_client_store.login_client;
  token_auth_method : Keeper_oauth_provider.token_endpoint_auth_method;
  allow_missing_callback_iss : bool;
  others : string list;
}

type completion = Tools_discovered of int | Credentials_published_discovery_failed
type shared_with = {
  users : string list;
  not_added : string list;
  stopped : string option;
  without_tools : (string * string) list;
}
type credential_write = Refresh_token | Client | Access_token | Expiry
type credential_publication = {
  completed_writes : credential_write list;
  interrupted_write : credential_write;
}

type status =
  | Awaiting_consent of float
  | Callback_admitted
  | Completed of { completion : completion; shared : shared_with option }
  | Failed of { shared : shared_with option }
  | Credential_publication_incomplete of credential_publication
  | Expired
  | Superseded

type admission = int

type stale_start = Newer_start_admitted

type entry = {
  attempt_id : string;
  keeper : string;
  provider_id : string;
  account : Keeper_oauth_account.t;
  state : string;
  in_flight : in_flight option;
  status : status;
}

(* This cell is the existing physical revision. Only a private account
   selection associates an opaque id with a host observation. A later
   observation of an external login change replaces that id. *)
type selection = { id : string; fingerprint : string }
type credential_revision = selection option Atomic.t
let fresh_revision () = Atomic.make None

module Laws = Login_sharing_laws

(* Where a Keeper's account gets its token. *)
type place =
  | Its_own
  | Shared_login
  | Unreadable_place of string

(* Whose credential it is: one Keeper's, or the one that several share. *)
type holder =
  | Held_by of string
  | Held_by_all

type renewal_end =
  | Renewal_stored
  | Renewal_failed of { may_pass : bool; reason : string }
  | Renewal_abandoned

type on_its_way = {
  settled : renewal_end Eio.Promise.t;
  settle : renewal_end Eio.Promise.u;
}

(* One Keeper's connection to one account. Another Keeper being taken off or
   renewing the login they share changes nothing here. *)
type link = {
  latest_start : admission;
  epoch : unit ref;
  catalog_revision : unit ref;
  place : place;
}

type credential = {
  (* Replaced when someone logs in and when a renewal could not be stored.
     While it stays, each newer credential came from renewing the one before
     it, so it is the same login. *)
  login : unit ref;
  revision : credential_revision;
  renewing : on_its_way option;
  (* When a renewal first learned that only a new login brings this
     credential back. Said of one credential, so whatever replaces the
     credential forgets it. *)
  login_ended_at : float option;
}

type link_key = string * string * Keeper_oauth_account.t
type credential_key = holder * string * Keeper_oauth_account.t

(* Start ordering and publication revisions belong to the same owner. A start
   that dies during discovery still outranks earlier starts, without changing
   the credential that was already attached. *)
type t = {
  base_path : string;
  mutex : Cross_context_mutex.t;
  mutable entries : entry list;
  mutable admitted : admission;
  mutable links : (link_key * link) list;
  mutable credentials : (credential_key * credential) list;
}
type scope = {
  base_path : string;
  keeper : string;
  provider_id : string;
  account : Keeper_oauth_account.t;
}
type attachment = {
  owner : t;
  scope : scope;
  place : place;
  epoch : unit ref;
  login : unit ref;
  credential_revision : credential_revision;
  observed_selection : selection option;
}
type catalog_publication = { attachment : attachment; revision : unit ref }
type catalog_observation = { observed_attachment : attachment; observed_revision : unit ref }
type 'a publication = Published of 'a | Publication_superseded | Publication_failed of string

let create ~base_path () : t =
  { base_path
  ; mutex = Cross_context_mutex.create ()
  ; entries = []
  ; admitted = 0
  ; links = []
  ; credentials = []
  }

(* The change observer runs under the table's lock, after the change it
   reports, with the table's workspace and the Keeper a status reader would
   now see differently. It must not call back into this table, must not
   yield and must not raise. The last installed observer wins. *)
let changed_observer : (base_path:string -> keeper:string -> unit) Atomic.t =
  Atomic.make (fun ~base_path:_ ~keeper:_ -> ())

let install_change_observer observer = Atomic.set changed_observer observer

let notify_changed (t : t) ~keeper =
  (Atomic.get changed_observer) ~base_path:t.base_path ~keeper

(* Publication callbacks may yield during local filesystem work. Eio waiters
   must yield too, while non-Eio callers must share the very same exclusion
   gate. Both paths release the lock when a callback raises. *)
let with_lock (t : t) f =
  Cross_context_mutex.with_lock t.mutex f

let with_durable_lock (t : t) f =
  (* Settlement must survive cancellation while waiting for an in-progress
     publication as well as while recording its terminal status. *)
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect (fun () -> with_lock t f)
  | Eio_guard.Non_eio -> with_lock t f

let registry_mutex = Mutex.create ()
let by_workspace = Hashtbl.create 1
let for_base_path base_path =
  Mutex.lock registry_mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock registry_mutex) (fun () ->
    match Hashtbl.find_opt by_workspace base_path with
    | Some owner -> owner
    | None ->
        let owner = create ~base_path () in
        Hashtbl.add by_workspace base_path owner;
        owner)

let holder_of ~keeper = function
  | Its_own -> Held_by keeper
  | Shared_login -> Held_by_all
  (* No token is read from here. The Keeper's own credential stands in, so
     that nothing about the shared one is said or changed through it. *)
  | Unreadable_place _ -> Held_by keeper

let set_link t key link = t.links <- (key, link) :: List.remove_assoc key t.links

let set_credential t key credential =
  t.credentials <- (key, credential) :: List.remove_assoc key t.credentials

let fresh_credential () : credential =
  {login=ref (); revision=fresh_revision (); renewing=None; login_ended_at=None}

let credential_for t key =
  match List.assoc_opt key t.credentials with
  | Some credential -> credential
  | None ->
      let credential = fresh_credential () in
      set_credential t key credential;
      credential

let place_on_disk (t : t) (keeper, provider_id, account) =
  match Keeper_shared_login.used_by ~base_path:t.base_path ~keeper ~provider_id ~account with
  | Ok false -> Its_own
  | Ok true -> Shared_login
  | Error problem -> Unreadable_place problem

let same_place left right =
  match left, right with
  | Its_own, Its_own | Shared_login, Shared_login | Unreadable_place _, Unreadable_place _ -> true
  | Its_own, (Shared_login | Unreadable_place _)
  | Shared_login, (Its_own | Unreadable_place _)
  | Unreadable_place _, (Its_own | Shared_login) -> false

(* The record on disk says where the token is. Work that read it from another
   place is not this connection's any more. *)
let link_for t key =
  let place = place_on_disk t key in
  match List.assoc_opt key t.links with
  | Some link when same_place link.place place -> link
  | Some link ->
      let link = {link with epoch=ref (); catalog_revision=ref (); place} in
      set_link t key link;
      link
  | None ->
      let link = {latest_start=0; epoch=ref (); catalog_revision=ref (); place} in
      set_link t key link;
      link

(* One connection: a Keeper, a service, and which of its accounts there. Two
   accounts at one service are two connections, so a start, a renewal or a
   disconnect for one never supersedes the other. *)
let scope_key (scope : scope) = scope.keeper, scope.provider_id, scope.account

let credential_key_of place (keeper, provider_id, account) =
  holder_of ~keeper place, provider_id, account

let credential_key (attachment : attachment) =
  credential_key_of attachment.place (scope_key attachment.scope)

let attachment_for (owner : t) ((keeper, provider_id, account) as key) =
  let link = link_for owner key in
  let credential = credential_for owner (credential_key_of link.place key) in
  {owner; scope={base_path=owner.base_path;keeper;provider_id;account};
   place=link.place;epoch=link.epoch;login=credential.login;
   credential_revision=credential.revision;
   observed_selection=Atomic.get credential.revision}

let capture_attachment t ~keeper ~provider_id ~account =
  with_lock t (fun () -> attachment_for t (keeper, provider_id, account))
let attachment_scope attachment = attachment.scope
let attachment_place (attachment : attachment) = attachment.place
let forget_selection (attachment : attachment) =
  ignore (Atomic.compare_and_set attachment.credential_revision attachment.observed_selection None)

let select_attachment (attachment : attachment) ~fingerprint =
  let cell = attachment.credential_revision in
  let existing () = match Atomic.get cell with
    | Some selected when String.equal fingerprint selected.fingerprint -> Some selected.id
    | Some _ | None -> None in
  match existing () with
  | Some _ as selected -> selected
  | None ->
    let id = Random_id.hex ~bytes:16 in
    (* A newer selection may have finished during local credential I/O.
       Never restore the old observation over it. *)
    if Atomic.compare_and_set cell attachment.observed_selection (Some { id; fingerprint })
    then Some id else existing ()

let matches_selection (attachment : attachment) ~fingerprint ~revision =
  match Atomic.get attachment.credential_revision with
  | Some selected when String.equal selected.fingerprint fingerprint ->
    String.equal selected.id revision
  | Some _ -> forget_selection attachment; false
  | None -> false

let catalog_scope publication = publication.attachment.scope

let same_credential_now (attachment : attachment) =
  match List.assoc_opt (credential_key attachment) attachment.owner.credentials with
  | None -> false, false
  | Some credential ->
      credential.login == attachment.login, credential.revision == attachment.credential_revision

let standing_locked (attachment : attachment) =
  let same_link =
    match List.assoc_opt (scope_key attachment.scope) attachment.owner.links with
    | None -> false
    | Some link -> link.epoch == attachment.epoch in
  let same_login, same_token = same_credential_now attachment in
  Laws.standing_of same_link same_login same_token

let attachment_current_locked attachment =
  match standing_locked attachment with
  | Laws.Current -> true
  | Laws.Renewed | Laws.Replaced | Laws.Taken_off -> false

let attachment_current attachment =
  with_lock attachment.owner (fun () -> attachment_current_locked attachment)

let login_goes_on attachment =
  with_lock attachment.owner (fun () -> Laws.session_goes_on (standing_locked attachment))

(* The same connection with the credential that is there now. *)
let taken_up_locked (attachment : attachment) =
  let credential = credential_for attachment.owner (credential_key attachment) in
  {attachment with login=credential.login; credential_revision=credential.revision;
   observed_selection=Atomic.get credential.revision}

let renewed_since attachment =
  with_lock attachment.owner (fun () ->
    match standing_locked attachment with
    | Laws.Renewed -> Some (taken_up_locked attachment)
    | Laws.Current | Laws.Replaced | Laws.Taken_off -> None)

let observe_catalog attachment =
  with_lock attachment.owner (fun () ->
    let link = link_for attachment.owner (scope_key attachment.scope) in
    {observed_attachment=attachment; observed_revision=link.catalog_revision})

let claim_catalog attachment expected =
  with_lock attachment.owner (fun () ->
    if not (attachment_current_locked attachment) then None
    else
      let key = scope_key attachment.scope in
      let link = link_for attachment.owner key in
      match expected with
      | Some prior when prior != link.catalog_revision -> None
      | Some _ | None ->
          let revision = ref () in
          set_link attachment.owner key {link with catalog_revision=revision};
          Some {attachment;revision})

let begin_catalog attachment = claim_catalog attachment None

let begin_catalog_if_unchanged observation =
  claim_catalog observation.observed_attachment (Some observation.observed_revision)

let publish_catalog publication ~write =
  let attachment = publication.attachment in
  with_lock attachment.owner (fun () ->
    match List.assoc_opt (scope_key attachment.scope) attachment.owner.links with
    | Some link when attachment_current_locked attachment
        && link.catalog_revision == publication.revision ->
        (match write () with Ok () -> Published () | Error detail -> Publication_failed detail)
    | None | Some _ -> Publication_superseded)

(* The Keepers whose screens show something else once this credential changes.
   For a shared one, those this table has met: it does not read the disk here,
   and a Keeper it never met has no reader waiting. *)
let shown_to t ((holder, provider_id, account) : credential_key) =
  match holder with
  | Held_by keeper -> [keeper]
  | Held_by_all ->
      List.filter_map (fun ((keeper, linked_provider, linked_account), (link : link)) ->
        match link.place with
        | Shared_login when String.equal linked_provider provider_id
            && Keeper_oauth_account.equal linked_account account -> Some keeper
        | Shared_login | Its_own | Unreadable_place _ -> None) t.links

let notify_all t keepers =
  List.iter (fun keeper -> notify_changed t ~keeper) (List.sort_uniq String.compare keepers)

(* The Keeper that asked is not looked at: it may have been taken off
   meanwhile, and the others still need the token that came back. *)
let keeps_answer_locked attachment =
  let same_login, same_token = same_credential_now attachment in
  Laws.keeps_answer same_login same_token

let publish_renewal attachment ~write =
  with_lock attachment.owner (fun () ->
    if not (keeps_answer_locked attachment) then Publication_superseded
    else
      let t = attachment.owner in
      let key = credential_key attachment in
      let before = credential_for t key in
      let renewed = {(fresh_credential ()) with login=before.login} in
      set_credential t key renewed;
      let lost () = set_credential t key {renewed with login=ref ()} in
      match write () with
      | Ok () ->
          if Option.is_some before.login_ended_at then notify_all t (shown_to t key);
          Published (taken_up_locked attachment)
      | Error detail -> lost (); Publication_failed detail
      | exception exn ->
          let backtrace = Printexc.get_raw_backtrace () in
          lost ();
          Printexc.raise_with_backtrace exn backtrace)

type renewal = { asked_with : attachment; on_its_way : on_its_way }

type renewal_turn =
  | Ask_the_service of renewal
  | Another_is_asking of renewal_end Eio.Promise.t
  | Already_renewed of attachment
  | Not_this_login

(* Not cancelled halfway: a renewal that was begun and that nobody ends would
   keep every later one waiting. *)
let begin_renewal attachment =
  with_durable_lock attachment.owner (fun () ->
    let key = credential_key attachment in
    let credential = credential_for attachment.owner key in
    match
      Laws.to_renew (standing_locked attachment) (Option.is_some credential.renewing),
      credential.renewing
    with
    | Laws.Wait_for_the_other, Some other -> Another_is_asking other.settled
    | Laws.Ask_now, (None | Some _) | Laws.Wait_for_the_other, None ->
        let settled, settle = Eio.Promise.create () in
        let on_its_way = {settled; settle} in
        set_credential attachment.owner key {credential with renewing=Some on_its_way};
        Ask_the_service {asked_with=attachment; on_its_way}
    | Laws.Take_the_new_token, (None | Some _) -> Already_renewed (taken_up_locked attachment)
    | Laws.Stop, (None | Some _) -> Not_this_login)

let end_renewal renewal outcome =
  let t = renewal.asked_with.owner in
  with_durable_lock t (fun () ->
    let key = credential_key renewal.asked_with in
    let credential = credential_for t key in
    match credential.renewing with
    | Some current when current == renewal.on_its_way ->
        set_credential t key {credential with renewing=None}
    (* Stored, or the credential is another one by now. *)
    | Some _ | None -> ());
  ignore (Eio.Promise.try_resolve renewal.on_its_way.settle outcome)

(* A refusal that arrives after a new login speaks of the credential that
   login replaced, so it is dropped. A later refusal of the same credential
   keeps the first moment. *)
let note_login_ended attachment ~at =
  with_lock attachment.owner (fun () ->
    let t = attachment.owner in
    let key = credential_key attachment in
    let credential = credential_for t key in
    if keeps_answer_locked attachment && Option.is_none credential.login_ended_at then (
      set_credential t key {credential with login_ended_at=Some at};
      notify_all t (shown_to t key)))

let login_ended_at t ~keeper ~provider_id ~account =
  with_lock t (fun () ->
    let key = keeper, provider_id, account in
    let link = link_for t key in
    Option.bind (List.assoc_opt (credential_key_of link.place key) t.credentials)
      (fun credential -> credential.login_ended_at))

let shared_login_ended_at t ~provider_id ~account =
  with_lock t (fun () ->
    Option.bind (List.assoc_opt (Held_by_all, provider_id, account) t.credentials)
      (fun credential -> credential.login_ended_at))

let supersede_open_entries t ~concerns =
  t.entries <- List.map (fun (entry : entry) ->
    if concerns entry then
      match entry.status with
      | Awaiting_consent _ | Callback_admitted -> {entry with in_flight=None;status=Superseded}
      | Completed _ | Failed _ | Credential_publication_incomplete _ | Expired | Superseded -> entry
    else entry) t.entries

(* What was read, asked or opened through this Keeper's connection is not
   this connection's any more, and its own credential is another one. The
   login it may share with others is left alone. *)
let retire_link t ((keeper, provider_id, account) as key) =
  t.admitted <- t.admitted + 1;
  let link = link_for t key in
  set_link t key {link with latest_start=t.admitted; epoch=ref (); catalog_revision=ref ()};
  set_credential t (Held_by keeper, provider_id, account) (fresh_credential ())

type 'a shared_login =
  | Left_alone
  | Replaced_if of ('a -> bool)

type 'a change = {
  taken_off : string list;
  joining : string list;
  write : unit -> 'a;
  shared_login : 'a shared_login;
}

let make_change ?(kept = fun (_ : entry) -> false) t ~provider_id ~account change =
  let shared = Held_by_all, provider_id, account in
  let shown = shown_to t shared in
  let cut keepers =
    List.iter (fun keeper -> retire_link t (keeper, provider_id, account)) keepers;
    supersede_open_entries t ~concerns:(fun (entry : entry) ->
      not (kept entry)
      && List.exists (String.equal entry.keeper) keepers
      && String.equal entry.provider_id provider_id
      && Keeper_oauth_account.equal entry.account account) in
  let settle ~replaced =
    (* One that did not get its record still has its own login, and that login
       may be on its way to being renewed: the answer must find it here. *)
    let came =
      List.filter
        (fun keeper ->
          match place_on_disk t (keeper, provider_id, account) with
          | Shared_login | Unreadable_place _ -> true
          | Its_own -> false)
        change.joining
    in
    cut came;
    if replaced then set_credential t shared (fresh_credential ());
    (* Look at the records again now, so that the next change of the shared
       login is told to the Keepers that still use it. *)
    List.iter (fun keeper -> ignore (link_for t (keeper, provider_id, account) : link))
      change.taken_off;
    notify_all t (change.taken_off @ came @ (if replaced then shown else [])) in
  cut change.taken_off;
  match change.write () with
  | written ->
      settle
        ~replaced:
          (match change.shared_login with
           | Left_alone -> false
           | Replaced_if replaced -> replaced written);
      written
  | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      settle
        ~replaced:
          (match change.shared_login with
           | Left_alone -> false
           | Replaced_if _ -> true);
      Printexc.raise_with_backtrace exn backtrace

let change t ~provider_id ~account ~decide =
  with_lock t (fun () ->
    let renewing keeper =
      Option.bind (List.assoc_opt (Held_by keeper, provider_id, account) t.credentials)
        (fun credential -> Option.map (fun way -> way.settled) credential.renewing) in
    Result.map (make_change t ~provider_id ~account) (decide ~renewing))

let retire_scope t ~keeper ~provider_id ~account ~local_delete =
  Result.join
    (change t ~provider_id ~account ~decide:(fun ~renewing:_ ->
       Ok
         { taken_off = [ keeper ]
         ; joining = []
         ; write = local_delete
         ; shared_login = Left_alone
         }))

let retire_keeper t ~keeper ~local_delete =
  with_lock t (fun () ->
    let its_keys =
      List.filter_map
        (fun (((linked, _provider_id, _account) as key), _link) ->
          if String.equal linked keeper then Some key else None)
        t.links
    in
    let concerns (entry : entry) = String.equal entry.keeper keeper in
    let opened =
      List.exists
        (fun (entry : entry) ->
          concerns entry
          &&
          match entry.status with
          | Awaiting_consent _ | Callback_admitted -> true
          | Completed _ | Failed _ | Credential_publication_incomplete _ | Expired | Superseded ->
            false)
        t.entries
    in
    List.iter (retire_link t) its_keys;
    supersede_open_entries t ~concerns;
    Fun.protect
      ~finally:(fun () -> if opened || its_keys <> [] then notify_changed t ~keeper)
      local_delete)

let expire ~now entry = match entry.status with
  | Awaiting_consent deadline when deadline <= now ->
      {entry with in_flight=None; status=Expired}
  | Awaiting_consent _ | Callback_admitted | Completed _ | Failed _
  | Credential_publication_incomplete _ | Expired
  | Superseded -> entry

let terminal = function Completed _ | Failed _ | Credential_publication_incomplete _
  | Expired | Superseded -> true
  | Awaiting_consent _ | Callback_admitted -> false

let admit t ~keeper ~provider_id ~account = with_lock t (fun () ->
  t.admitted <- t.admitted + 1;
  let key = (keeper, provider_id, account) in
  set_link t key {(link_for t key) with latest_start=t.admitted};
  t.admitted)

let remember t admission ~now ~ttl_sec in_flight =
  let flow = in_flight.pending in
  let attempt_id = Random_id.hex ~bytes:16 in
  with_lock t (fun () ->
    let same_scope (entry : entry) = entry.keeper=flow.Keeper_oauth_flow.keeper
      && entry.provider_id=flow.Keeper_oauth_flow.provider_id
      && Keeper_oauth_account.equal entry.account flow.Keeper_oauth_flow.account in
    let entries = List.map (expire ~now) t.entries in
    (* Starts are ordered by the admission issued when they began, not by
       which one's discovery and registration finished first: a later start
       that fails before reaching this table still consumed its admission,
       so the newest admission issued to this Keeper and provider — not only
       the entries that survived to register — decides. A start for another
       scope does not. This earlier one is refused rather than retiring the
       consent its operator was just shown. *)
    let newest_for_scope =
      (link_for t (flow.Keeper_oauth_flow.keeper, flow.Keeper_oauth_flow.provider_id,
                   flow.Keeper_oauth_flow.account)).latest_start in
    if newest_for_scope > admission then Error Newer_start_admitted
    else begin
      (* A new operator attempt retires the previous consent for the same
         scope, but cannot cancel a callback already admitted to publication.
         Completed metadata lives until that scope starts another attempt. *)
      let entries = entries
        |> List.filter (fun entry -> not (same_scope entry && terminal entry.status))
        |> List.map (fun entry -> match entry.status with
          | Awaiting_consent _ when same_scope entry ->
              {entry with in_flight=None; status=Superseded}
          (* The publication an admitted callback already holds cannot be
             cancelled, but its result must not overwrite the newer attempt's
             tokens: superseding the entry makes the older finish a no-op
             instead of a second writer. *)
          | Callback_admitted when same_scope entry ->
              {entry with in_flight=None; status=Superseded}
          | Awaiting_consent _ | Callback_admitted | Completed _ | Failed _
          | Credential_publication_incomplete _
          | Expired | Superseded -> entry) in
      t.entries <- {attempt_id; keeper=flow.Keeper_oauth_flow.keeper;
        provider_id=flow.Keeper_oauth_flow.provider_id; account=flow.Keeper_oauth_flow.account;
        state=flow.Keeper_oauth_flow.state;
        in_flight=Some in_flight; status=Awaiting_consent (now +. ttl_sec)} :: entries;
      notify_changed t ~keeper:flow.Keeper_oauth_flow.keeper;
      Ok attempt_id
    end)

let take t ~now ~state =
  with_lock t (fun () ->
    let found = ref None in
    t.entries <- List.map (fun entry ->
      let entry = expire ~now entry in
      match entry.status, entry.in_flight with
      | Awaiting_consent _, Some held when entry.state=state ->
          found := Some held;
          (* Admission and verifier removal publish in one locked update. *)
          {entry with in_flight=None; status=Callback_admitted}
      | (Awaiting_consent _ | Callback_admitted | Completed _ | Failed _
        | Credential_publication_incomplete _
        | Expired | Superseded), (Some _ | None) -> entry) t.entries;
    Option.iter (fun (held : in_flight) ->
      notify_changed t ~keeper:held.pending.Keeper_oauth_flow.keeper) !found;
    !found)

let status t ~now ~attempt_id ~keeper ~provider_id ~account =
  with_lock t (fun () ->
    t.entries <- List.map (expire ~now) t.entries;
    List.find_opt (fun entry -> entry.attempt_id=attempt_id
      && entry.keeper=keeper && entry.provider_id=provider_id
      && Keeper_oauth_account.equal entry.account account) t.entries
    |> Option.map (fun entry -> entry.status))

let awaiting t ~now ~attempt_id ~keeper ~provider_id ~account =
  with_lock t (fun () ->
    t.entries <- List.map (expire ~now) t.entries;
    List.find_map (fun entry ->
      if entry.attempt_id=attempt_id && entry.keeper=keeper
         && entry.provider_id=provider_id && Keeper_oauth_account.equal entry.account account
      then (match entry.status, entry.in_flight with
        | Awaiting_consent _, Some held -> Some held
        | (Awaiting_consent _ | Callback_admitted | Completed _ | Failed _
          | Credential_publication_incomplete _ | Expired | Superseded), (Some _ | None) -> None)
      else None) t.entries)

type settlement = Recorded | Not_admitted

let finish ?shared t ~state outcome =
  with_durable_lock t (fun () ->
    let recorded = ref None in
    t.entries <- List.map (fun entry ->
      if entry.state=state && entry.status=Callback_admitted
      then (recorded := Some entry.keeper;
        {entry with status=(match outcome with
          | Ok completion -> Completed {completion; shared}
          | Error () -> Failed {shared})})
      else entry) t.entries;
    match !recorded with
    | Some keeper -> notify_changed t ~keeper; Recorded
    | None -> Not_admitted)

let waiting t ~now = with_lock t (fun () ->
  t.entries <- List.map (expire ~now) t.entries;
  List.fold_left (fun count entry -> match entry.status with
    | Awaiting_consent _ -> count+1
    | Callback_admitted | Completed _ | Failed _ | Credential_publication_incomplete _
    | Expired | Superseded -> count)
    0 t.entries)

let write_its_own_login t (published : entry) ~write =
  let key = published.keeper, published.provider_id, published.account in
  set_credential t (Held_by published.keeper, published.provider_id, published.account)
    (fresh_credential ());
  let interrupted completed_writes interrupted_write =
    let progress = {completed_writes=List.rev completed_writes; interrupted_write} in
    t.entries <- List.map (fun (entry : entry) ->
      if entry.state=published.state && entry.status=Callback_admitted
      then {entry with status=Credential_publication_incomplete progress}
      else entry) t.entries;
    notify_changed t ~keeper:published.keeper in
  let rec publish completed = function
    | [] -> Published (attachment_for t key)
    | stage :: rest ->
        (match write stage with
         | Ok () -> publish (stage :: completed) rest
         | Error detail -> interrupted completed stage; Publication_failed detail
         | exception exn ->
             let backtrace = Printexc.get_raw_backtrace () in
             interrupted completed stage;
             Printexc.raise_with_backtrace exn backtrace) in
  publish [] [Refresh_token; Client; Access_token; Expiry]

type 'a storing =
  | Its_own_login of (credential_write -> (unit, string) result)
  | A_shared_login of ('a, string) result change

let publish_login t ~state ~decide =
  with_lock t (fun () ->
    match List.find_opt (fun (entry : entry) -> entry.state=state && entry.status=Callback_admitted)
      t.entries with
    | None -> Publication_superseded
    | Some entry ->
      match decide () with
      | Error reason -> Publication_failed reason
      | Ok (Its_own_login write) ->
          (match write_its_own_login t entry ~write with
           | Published attachment -> Published (attachment, None)
           | Publication_superseded -> Publication_superseded
           | Publication_failed detail -> Publication_failed detail)
      | Ok (A_shared_login change) ->
          (match
             make_change t ~provider_id:entry.provider_id ~account:entry.account change
               ~kept:(fun other -> String.equal other.state state)
           with
           | Error detail -> Publication_failed detail
           | Ok written ->
               Published
                 (attachment_for t (entry.keeper, entry.provider_id, entry.account), Some written)))
