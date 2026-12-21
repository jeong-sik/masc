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
  let code_bytes = 16
  let prefix = "masc-link-"
  let is_link_code text = String.starts_with ~prefix (String.trim text)
  let lifetime = Ptime.Span.of_int_s (10 * 60)

  type redeemed =
    { person : User_id.t
    ; account : t
    }

  module Person_map = Map.Make (User_id)
  module Code_map = Map.Make (String)

  type entry =
    { person : User_id.t
    ; issued_at : Ptime.t
    }

  (* [by_person] names the one live code of each person, and [by_code]
     holds an entry for exactly the codes [by_person] names. *)
  type codes =
    { by_code : entry Code_map.t
    ; by_person : string Person_map.t
    }

  (* The lock is held for map work only, with no I/O and no Eio switch
     inside, as the JWKS cache of Oidc_slack_exchange holds its own. *)
  type store =
    { mutex : Mutex.t
    ; mutable codes : codes
    }

  let create () =
    { mutex = Mutex.create (); codes = { by_code = Code_map.empty; by_person = Person_map.empty } }
  ;;

  let age ~now (entry : entry) = Ptime.diff now entry.issued_at
  let expired ~now entry = Ptime.Span.compare (age ~now entry) lifetime >= 0

  (* A code issued after [now] is not live, but it is not expired either: a
     clock that went back hides it until the clock passes its issue again. *)
  let live ~now entry =
    Ptime.Span.compare (age ~now entry) Ptime.Span.zero >= 0 && not (expired ~now entry)
  ;;

  let without code (entry : entry) codes =
    { by_code = Code_map.remove code codes.by_code; by_person = Person_map.remove entry.person codes.by_person }
  ;;

  let swept ~now codes =
    Code_map.fold
      (fun code entry codes -> if expired ~now entry then without code entry codes else codes)
      codes.by_code
      codes
  ;;

  let issue store ~now ~person =
    let code = prefix ^ Random_id.hex ~bytes:code_bytes in
    let entry = { person; issued_at = now } in
    Mutex.protect store.mutex (fun () ->
      let codes = swept ~now store.codes in
      let by_code =
        match Person_map.find_opt person codes.by_person with
        | Some earlier -> Code_map.remove earlier codes.by_code
        | None -> codes.by_code
      in
      store.codes
      <- { by_code = Code_map.add code entry by_code; by_person = Person_map.add person code codes.by_person };
      code)
  ;;

  let redeem store ~now ~team_id ~slack_user_id text =
    Mutex.protect store.mutex (fun () ->
      let codes = swept ~now store.codes in
      match Code_map.find_opt text codes.by_code with
      | Some entry when live ~now entry ->
        store.codes <- without text entry codes;
        Some ({ person = entry.person; account = { team_id; slack_user_id } } : redeemed)
      | Some (_ : entry) | None ->
        store.codes <- codes;
        None)
  ;;
end
