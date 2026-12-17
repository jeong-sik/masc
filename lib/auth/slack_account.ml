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

module Link_codes = struct
  let code_bytes = 32
  let lifetime = Ptime.Span.of_int_s (10 * 60)

  type pending =
    { keeper : string
    ; account : t
    ; display_name : string option
    }

  module Account_map = Map.Make (struct
      type nonrec t = t

      let compare a b =
        match Slack_team_id.compare a.team_id b.team_id with
        | 0 -> Slack_user_id.compare a.slack_user_id b.slack_user_id
        | order -> order
      ;;
    end)

  module Code_map = Map.Make (String)

  type entry =
    { pending : pending
    ; issued_at : Ptime.t
    }

  (* [by_account] names the one live code of each account, and [by_code]
     holds an entry for exactly the codes [by_account] names. *)
  type codes =
    { by_code : entry Code_map.t
    ; by_account : string Account_map.t
    }

  (* The lock is held for map work only, with no I/O and no Eio switch
     inside, as the JWKS cache of Oidc_slack_exchange holds its own. *)
  type store =
    { mutex : Mutex.t
    ; mutable codes : codes
    }

  let create () =
    { mutex = Mutex.create (); codes = { by_code = Code_map.empty; by_account = Account_map.empty } }
  ;;

  let age ~now entry = Ptime.diff now entry.issued_at
  let expired ~now entry = Ptime.Span.compare (age ~now entry) lifetime >= 0

  (* A code issued after [now] is not live, but it is not expired either: a
     clock that went back hides it until the clock passes its issue again. *)
  let live ~now entry =
    Ptime.Span.compare (age ~now entry) Ptime.Span.zero >= 0 && not (expired ~now entry)
  ;;

  let without code entry codes =
    { by_code = Code_map.remove code codes.by_code
    ; by_account = Account_map.remove entry.pending.account codes.by_account
    }
  ;;

  let swept ~now codes =
    Code_map.fold
      (fun code entry codes -> if expired ~now entry then without code entry codes else codes)
      codes.by_code
      codes
  ;;

  let issue store ~now ~keeper ~display_name ~team_id ~slack_user_id =
    let account = { team_id; slack_user_id } in
    let code = Random_id.hex ~bytes:code_bytes in
    let entry = { pending = { keeper; account; display_name }; issued_at = now } in
    Mutex.protect store.mutex (fun () ->
      let codes = swept ~now store.codes in
      let by_code =
        match Account_map.find_opt account codes.by_account with
        | Some earlier -> Code_map.remove earlier codes.by_code
        | None -> codes.by_code
      in
      store.codes
      <- { by_code = Code_map.add code entry by_code
         ; by_account = Account_map.add account code codes.by_account
         };
      code)
  ;;

  let peek store ~now code =
    Mutex.protect store.mutex (fun () ->
      store.codes <- swept ~now store.codes;
      match Code_map.find_opt code store.codes.by_code with
      | Some entry when live ~now entry -> Some entry.pending
      | Some (_ : entry) | None -> None)
  ;;

  let redeem store ~now code =
    Mutex.protect store.mutex (fun () ->
      let codes = swept ~now store.codes in
      match Code_map.find_opt code codes.by_code with
      | Some entry when live ~now entry ->
        store.codes <- without code entry codes;
        Some entry.pending.account
      | Some (_ : entry) | None ->
        store.codes <- codes;
        None)
  ;;
end
