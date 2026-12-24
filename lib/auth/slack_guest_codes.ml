(* See the interface. *)

open Authz_types

let is_invitation = Slack_control_code.contains Guest
let lifetime = Ptime.Span.of_int_s (24 * 60 * 60)

module Invitation_id = Authz_id.Make ()

type invitation =
  { id : Invitation_id.t
  ; issued_at : Ptime.t
  }

type issued = { invitation : invitation; code : string }

type entry =
  { author : User_id.t
  ; owner_link : Authz_record.Hash.t
  ; engine_name : Engine_name.t
  ; reference : invitation
  }

module Code_map = Map.Make (String)

(* The lock is held for map work only, with no I/O and no Eio switch
   inside, as {!Slack_account.Link_codes} holds its own. *)
type store =
  { mutex : Mutex.t
  ; mutable codes : entry Code_map.t
  }

let create () = { mutex = Mutex.create (); codes = Code_map.empty }
let phase ~now entry =
  let age = Ptime.diff now entry.reference.issued_at in
  if Ptime.Span.compare age lifetime >= 0 then Connector_laws.Absent_code
  else if Ptime.Span.compare age Ptime.Span.zero < 0 then Before_issue
  else Live_code
;;

let swept ~now codes =
  Code_map.filter (fun _ entry -> phase ~now entry <> Connector_laws.Absent_code) codes
;;

let issue store ~now ~owner_link ~author ~engine_name =
  let rec draw () =
    let code = Slack_control_code.draw Guest in
    let open Result.Syntax in
    let* id = Invitation_id.of_string (Random_id.hex ~bytes:16) in
    let invitation = { id; issued_at = now } in
    let entry = { author; engine_name; owner_link; reference = invitation } in
    let added =
      Mutex.protect store.mutex (fun () ->
        let codes = swept ~now store.codes in
        if Code_map.mem code codes ||
           Code_map.exists (fun _ item -> Invitation_id.equal item.reference.id id) codes
        then false
        else (store.codes <- Code_map.add code entry codes; true))
    in
    if added then Ok { invitation; code } else draw ()
  in
  draw ()
;;

let owner_scope ~owner_link ~author ~engine_name entry =
  if Engine_name.equal entry.engine_name engine_name
     && User_id.equal entry.author author
     && Authz_record.Hash.equal entry.owner_link owner_link
  then Connector_laws.Same_owner
  else Outside_scope
;;

let pending store ~now ~owner_link ~author ~engine_name =
  let newest a b =
    let time = Ptime.compare b.issued_at a.issued_at in
    if time = 0 then Invitation_id.compare a.id b.id else time
  in
  Mutex.protect store.mutex (fun () ->
    let codes = swept ~now store.codes in
    store.codes <- codes;
    Code_map.fold (fun _ entry acc ->
      let scope = owner_scope ~owner_link ~author ~engine_name entry in
      match fst (Connector_laws.code_step (phase ~now entry) scope List_code) with
      | Listed_code -> entry.reference :: acc
      | Hidden_code | Withdrawn_code | Spent_code -> acc) codes [])
  |> List.sort newest
;;

(* This is the only transition that consumes an entry. The lookup, decision
   and removal run under one lock with no suspension point. *)
let apply store ~now ~scope ~request code entry =
  let result, next = Connector_laws.code_step (phase ~now entry) scope request in
  (match next with
   | Absent_code -> store.codes <- Code_map.remove code store.codes
   | Before_issue | Live_code -> ());
  result
;;

let withdraw store ~now ~owner_link ~author ~engine_name id =
  Mutex.protect store.mutex (fun () ->
    Code_map.exists (fun code entry ->
      Invitation_id.equal entry.reference.id id &&
      let scope = owner_scope ~owner_link ~author ~engine_name entry in
      apply store ~now ~scope ~request:Withdraw_code code entry = Withdrawn_code)
      store.codes)
;;

let redeem store ~now ~engine_name text =
  Mutex.protect store.mutex (fun () ->
    match Code_map.find_opt text store.codes with
    | None -> None
    | Some entry ->
      let scope =
        if Engine_name.equal entry.engine_name engine_name then Connector_laws.Receiving_app
        else Outside_scope in
      match apply store ~now ~scope ~request:Redeem_code text entry with
      | Spent_code -> Some (entry.author, entry.owner_link)
      | Hidden_code | Listed_code | Withdrawn_code -> None)
;;
