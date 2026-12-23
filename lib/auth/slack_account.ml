(* See the interface. *)

open Authz_types

type t =
  { team_id : Slack_team_id.t
  ; slack_user_id : Slack_user_id.t
  }

let team_id account = account.team_id
let slack_user_id account = account.slack_user_id

let of_id_token identity =
  { team_id = Oidc_slack.team_id identity; slack_user_id = Oidc_slack.slack_user_id identity }
;;

let code_lifetime = Ptime.Span.of_int_s (10 * 60)

(* What a code will do when a Slack account sends it, fixed when it is
   issued. *)
module type Claim = sig
  type t

  val compare : t -> t -> int
  val kind : Slack_control_code.kind
end

module Codes (Claim : Claim) = struct
  module Claim_map = Map.Make (Claim)
  module Code_map = Map.Make (String)

  type entry =
    { claim : Claim.t
    ; issued_at : Ptime.t
    }

  (* [by_claim] names the one live code of each claim, and [by_code]
     holds an entry for exactly the codes [by_claim] names. *)
  type codes =
    { by_code : entry Code_map.t
    ; by_claim : string Claim_map.t
    }

  (* The lock is held for map work only, with no I/O and no Eio switch
     inside, as the JWKS cache of Oidc_slack_exchange holds its own. *)
  type store =
    { mutex : Mutex.t
    ; mutable codes : codes
    }

  let create () =
    { mutex = Mutex.create (); codes = { by_code = Code_map.empty; by_claim = Claim_map.empty } }
  ;;

  let age ~now entry = Ptime.diff now entry.issued_at
  let expired ~now entry = Ptime.Span.compare (age ~now entry) code_lifetime >= 0

  (* A code issued after [now] is not live, but it is not expired either: a
     clock that went back hides it until the clock passes its issue again. *)
  let live ~now entry =
    Ptime.Span.compare (age ~now entry) Ptime.Span.zero >= 0 && not (expired ~now entry)
  ;;

  let without code entry codes =
    { by_code = Code_map.remove code codes.by_code; by_claim = Claim_map.remove entry.claim codes.by_claim }
  ;;

  let swept ~now codes =
    Code_map.fold
      (fun code entry codes -> if expired ~now entry then without code entry codes else codes)
      codes.by_code
      codes
  ;;

  let issue store ~now claim =
    let code = Slack_control_code.draw Claim.kind in
    let entry = { claim; issued_at = now } in
    Mutex.protect store.mutex (fun () ->
      let codes = swept ~now store.codes in
      let by_code =
        match Claim_map.find_opt claim codes.by_claim with
        | Some earlier -> Code_map.remove earlier codes.by_code
        | None -> codes.by_code
      in
      store.codes
      <- { by_code = Code_map.add code entry by_code; by_claim = Claim_map.add claim code codes.by_claim };
      code)
  ;;

  (* [admits] is asked before the code is spent, so a code that reached the
     wrong place stays live. *)
  let redeem store ~now ~admits text =
    Mutex.protect store.mutex (fun () ->
      let codes = swept ~now store.codes in
      match Code_map.find_opt text codes.by_code with
      | Some entry when live ~now entry && admits entry.claim ->
        store.codes <- without text entry codes;
        Some entry.claim
      | Some (_ : entry) | None ->
        store.codes <- codes;
        None)
  ;;

  let withdraw store ~now texts =
    Mutex.protect store.mutex (fun () ->
      store.codes
      <- List.fold_left
           (fun codes text ->
             match Code_map.find_opt text codes.by_code with
             | Some entry -> without text entry codes
             | None -> codes)
           (swept ~now store.codes)
           texts)
  ;;
end

module Link_codes = struct
  module Codes = Codes (struct
      include User_id

      let kind = Slack_control_code.Link
    end)

  type store = Codes.store

  let create = Codes.create
  let is_link_code = Slack_control_code.contains Link
  let lifetime = code_lifetime

  type redeemed =
    { person : User_id.t
    ; account : t
    }

  let issue store ~now ~person = Codes.issue store ~now person

  let redeem store ~now ~team_id ~slack_user_id text =
    Codes.redeem store ~now ~admits:(fun (_ : User_id.t) -> true) text
    |> Option.map (fun person -> { person; account = { team_id; slack_user_id } })
  ;;
end

module Owner_codes = struct
  module App = Oidc_login_transaction.Slack_link

  type claim =
    { manager : User_id.t
    ; session : Session_id.t
    ; engine_name : Engine_name.t
    ; app : App.installation
    }

  module Codes = Codes (struct
      type t = claim

      (* A manager has one code for a Keeper, whichever app or session it was
         made for. *)
      let compare a b =
        match User_id.compare a.manager b.manager with
        | 0 -> Engine_name.compare a.engine_name b.engine_name
        | order -> order
      ;;

      let kind = Slack_control_code.Owner
    end)

  type store = Codes.store

  let create = Codes.create
  let is_owner_code = Slack_control_code.contains Owner
  let lifetime = code_lifetime

  type redeemed =
    { manager : User_id.t
    ; session : Session_id.t
    ; app : App.installation
    ; account : t
    }

  let issue store ~now ~manager ~session ~engine_name ~app =
    Codes.issue store ~now { manager; session; engine_name; app }
  ;;

  let redeem store ~now ~engine_name ~app:({ app_id; team_id } : App.installation) ~slack_user_id text =
    let admits (claim : claim) =
      Engine_name.equal claim.engine_name engine_name
      && String.equal claim.app.app_id app_id
      && Slack_team_id.equal claim.app.team_id team_id
    in
    Codes.redeem store ~now ~admits text
    |> Option.map (fun ({ manager; session; engine_name = _; app } : claim) ->
      { manager; session; app; account = { team_id; slack_user_id } })
  ;;

  let withdraw store ~now text = Codes.withdraw store ~now (Slack_control_code.all Owner text)
end
