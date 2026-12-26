(* Only the intended initial records of this installation may be resumed. The
   Fresh_bootstrap workspace id commits to the public plan, including the two
   credential digests. A copied or edited plan is not authority for another
   installation. Existing principals and sessions are never reissued. *)
module Types = Authz_types
module Record = Authz_record
module Zone = Authz_zone
module Local = Authz_local_operator
module Cookie = Authz_browser_session.Cookie
module Invite = Authz_invite_event
module Session = Authz_session_event

open Result.Syntax
let id result = Result.map_error Authz_id.error_to_string result

type t =
  { user_id : Types.User_id.t
  ; namespace : Types.Account_home_namespace.t
  ; invite_id : Types.Invite_id.t
  ; invite_digest : Invite.Token_digest.t
  ; expires : int
  ; keepers : Types.Engine_name.t list
  ; session_id : Types.Session_id.t
  ; session_digest : Session.Secret_digest.t
  ; key_digest : string
  }

let user_id p = p.user_id
let operator_keepers p = p.keepers

let encode p =
  Yojson.Safe.to_string
    (`List
        [ `String (Types.User_id.to_string p.user_id)
        ; `String (Types.Account_home_namespace.to_string p.namespace)
        ; `String (Types.Invite_id.to_string p.invite_id)
        ; `String (Invite.Token_digest.to_hex p.invite_digest)
        ; `Int p.expires
        ; `List (List.map (fun n -> `String (Types.Engine_name.to_string n)) p.keepers)
        ; `String (Types.Session_id.to_string p.session_id)
        ; `String (Session.Secret_digest.to_hex p.session_digest)
        ; `String p.key_digest
        ])
;;

let workspace_id p =
  id (Types.Workspace_id.of_string (Agent_core_sha256.hex ("masc-initial-operator-v1\n" ^ encode p)))
;;

let decode raw =
  let malformed = Error "invalid initial operator plan" in
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error _ -> malformed
  | `List
      [ `String user
      ; `String home
      ; `String invite
      ; `String token
      ; `Int expires
      ; `List names
      ; `String session
      ; `String secret
      ; `String key_digest
      ] ->
    let* user_id = id (Types.User_id.of_string user) in
    let* namespace = id (Types.Account_home_namespace.of_string home) in
    let* invite_id = id (Types.Invite_id.of_string invite) in
    let* session_id = id (Types.Session_id.of_string session) in
    let rec engines found = function
      | [] -> Ok (List.rev found)
      | `String name :: tail ->
        let* name = id (Types.Engine_name.of_string name) in
        engines (name :: found) tail
      | _ -> malformed
    in
    let* keepers = engines [] names in
    (match Invite.Token_digest.of_hex token, Session.Secret_digest.of_hex secret with
     | Some invite_digest, Some session_digest when Local.is_valid_key key_digest ->
       Ok
         { user_id
         ; namespace
         ; invite_id
         ; invite_digest
         ; expires
         ; keepers
         ; session_id
         ; session_digest
         ; key_digest
         }
     | _ -> malformed)
  | _ -> malformed
;;

let create ~expires ~keepers =
  let draw () = Random_id.hex ~bytes:16 in
  let* user_id = id (Types.User_id.of_string (draw ())) in
  let* namespace = id (Types.Account_home_namespace.of_string (draw ())) in
  let* invite_id = id (Types.Invite_id.of_string (draw ())) in
  let* session_id = id (Types.Session_id.of_string (draw ())) in
  let key = Local.draw_key ()
  and secret = Random_id.hex ~bytes:32 in
  let cookie_value = Types.Session_id.to_string session_id ^ "." ^ secret in
  (* A random digest with no associated bearer token grants nothing through
     the public invitation redemption endpoint. *)
  match
    Cookie.of_value cookie_value, Invite.Token_digest.of_hex (Random_id.hex ~bytes:32)
  with
  | None, _ | _, None -> Error "initial session or enrollment digest could not be formed"
  | Some cookie, Some invite_digest ->
    let p =
      { user_id
      ; namespace
      ; invite_id
      ; expires
      ; session_id
      ; invite_digest
      ; session_digest = Session.Secret_digest.of_secret secret
      ; key_digest = Agent_core_sha256.hex key
      ; keepers = List.sort_uniq Types.Engine_name.compare keepers
      }
    in
    Ok (p, key, cookie)
;;

let draft author kind body =
  Result.map
    (fun body -> { Zone.author; kind; body })
    (Result.map_error Authz_body.error_to_string body)
;;

let invitation ~invite_id ~token_digest ~expires =
  draft
    Authz_records.Author.Local_operator
    Record.Kind.Invite
    (Invite.to_body
       (Issued { invite_id; token_digest; expires_at_ms = expires; role = Admin }))
;;

let admission p ~invite_id =
  let* workspace_id = workspace_id p in
  draft
    (Authz_records.Author.Authenticated (Types.Principal.Human p.user_id))
    Record.Kind.Admission
    (Authz_admission_event.to_body
       { user_id = p.user_id
       ; identity = Authz_external_identity.local_operator
       ; through = Invite invite_id
       ; membership = { workspace_id; account_home_namespace = p.namespace }
       })
;;

let records p =
  let* workspace_id = workspace_id p in
  let local = Authz_records.Author.Local_operator in
  let human = Authz_records.Author.Authenticated (Types.Principal.Human p.user_id) in
  let* mode =
    draft
      local
      Record.Kind.Mode_event
      (Authz_mode_event.to_body { event = Fresh_bootstrap; workspace_id })
  in
  let* invite =
    invitation ~invite_id:p.invite_id ~token_digest:p.invite_digest ~expires:p.expires
  in
  let* admission = admission p ~invite_id:p.invite_id in
  let* session =
    draft
      human
      Record.Kind.Session
      (Session.to_body
         (Issued
            { session_id = p.session_id
            ; user_id = p.user_id
            ; secret_digest = p.session_digest
            ; replaces = None
            }))
  in
  let rec keepers acc = function
    | [] -> Ok (List.rev_append acc [ session ])
    | name :: rest ->
      let e = Authz_keeper_event.Operator_registered name in
      let* d =
        draft local (Authz_keeper_event.record_kind e) (Authz_keeper_event.to_body e)
      in
      keepers (d :: acc) rest
  in
  let* tail = keepers [] p.keepers in
  Ok (mode :: invite :: admission :: tail)
;;

(* Compare verified log records in order, including their author and full
   typed body. A revocation, manual activation or any other divergence cannot
   become a reason to append an initial grant. *)
let matches head (r : Record.t) (d : Zone.draft) =
  match Record.make ~head ~at_ms:r.at_ms ~author:d.author ~kind:d.kind ~body:d.body with
  | Ok intended -> Record.Hash.equal r.hash intended.hash
  | Error _ -> false
;;

(* A restart may follow an expired initial invite. Its replacement still has
   the ordinary short lifetime. Its digest commits to a domain disjoint from
   Token_digest.of_token: there is no bearer token to send to a signup route.
   The initial admission names only the operator in this plan. *)
let renewal p ~expires =
  let binding = encode p ^ "\n" ^ string_of_int expires in
  let* invite_id =
    id
      (Types.Invite_id.of_string (Agent_core_sha256.hex ("masc-initial-operator-renew-id-v1\n" ^ binding)))
  in
  match
    Invite.Token_digest.of_hex
      (Agent_core_sha256.hex ("masc-initial-operator-unpresentable-v1\n" ^ binding))
  with
  | None -> Error "could not form the initial operator enrollment digest"
  | Some token_digest ->
    let* grant = invitation ~invite_id ~token_digest ~expires in
    let* admit = admission p ~invite_id in
    Ok (grant, admit)
;;

let remaining ~base_path ~invite_lifetime_ms p planned =
  let divergence = Error "authorization history differs from initial operator plan" in
  let step (head, expires, suffix) (r : Record.t) =
    match suffix with
    | [] -> Ok (Record.head_after r, expires, [])
    | d :: tail when matches head r d -> Ok (Record.head_after r, expires, tail)
    | d :: tail when d.kind = Record.Kind.Admission && r.at_ms >= expires ->
      (match Invite.of_body r.body with
       | Ok (Issued grant)
         when grant.expires_at_ms > r.at_ms
              && grant.expires_at_ms - r.at_ms <= invite_lifetime_ms ->
         let* expected, admit = renewal p ~expires:grant.expires_at_ms in
         if matches head r expected
         then Ok (Record.head_after r, grant.expires_at_ms, admit :: tail)
         else divergence
       | Ok (Issued _ | Issued_narrowed _ | Revoked _) | Error _ -> divergence)
    | _ :: _ -> divergence
  in
  match
    Authz_log.open_at_start
      ~path:(Authz_log.path_of_base_path ~base_path)
      ~init:(Record.genesis, p.expires, planned)
      ~step
  with
  | Ok (_, result, _) -> Ok result
  | Error error -> Error (Authz_log.open_error_to_string Fun.id error)
;;

let finish ~base_path ~external_store ~now_ms ~invite_lifetime_ms p =
  let* planned = records p in
  let* head, expires, suffix = remaining ~base_path ~invite_lifetime_ms p planned in
  let write = Result.map_error Local.write_error_to_string in
  match suffix with
  | [] -> write (Local.finish_initial_setup ~base_path)
  | _ when Record.next_seq head <= 1 -> Error "initial activation has not been committed"
  | _ ->
    let* key =
      Result.map_error Local.verify_error_to_string (Local.read_key ~base_path)
    in
    let* cookie =
      Result.map_error Local.session_read_error_to_string (Local.read_session ~base_path)
    in
    let* () =
      if
        Eqaf.equal p.key_digest (Agent_core_sha256.hex key)
        && Types.Session_id.equal p.session_id (Cookie.session_id cookie)
        && Session.Secret_digest.equal p.session_digest (Cookie.secret_digest cookie)
      then Ok ()
      else Error "initial credential files disagree with the installation plan"
    in
    let* zone =
      Result.map_error
        Zone.open_error_to_string
        (Zone.open_at_start ~changes:None
           ~now_ms
           ~log_path:(Authz_log.path_of_base_path ~base_path)
           ~store_path:external_store)
    in
    let* snapshot = Result.map_error Zone.uncertain_detail (Zone.read zone) in
    let* () =
      if Record.Hash.equal (Record.head_hash (snapshot :> Zone.snapshot).head) (Record.head_hash head)
      then Ok ()
      else Error "authorization history changed during initial operator recovery"
    in
    let refresh before tail =
      let now = now_ms () in
      if now < expires
      then Ok suffix
      else
        let* invite, admit = renewal p ~expires:(now + invite_lifetime_ms) in
        Ok (List.rev_append before (invite :: admit :: tail))
    in
    let* suffix =
      match suffix with
      | d :: tail when d.Zone.kind = Record.Kind.Admission -> refresh [] tail
      | initial :: d :: tail
        when initial.Zone.kind = Record.Kind.Invite && d.Zone.kind = Record.Kind.Admission
        -> refresh [ initial ] tail
      | ([] | _ :: _) as rest -> Ok rest
    in
    let rec commit = function
      | [] -> write (Local.finish_initial_setup ~base_path)
      | d :: rest ->
        let* _ = Result.map_error Zone.error_detail (Zone.commit zone d) in
        commit rest
    in
    commit suffix
;;

let resume ~base_path ~external_store ~now_ms ~invite_lifetime_ms =
  let* staged = Local.read_initial_setup ~base_path in
  match staged with
  | None -> Ok ()
  | Some raw ->
    let* plan = decode raw in
    finish ~base_path ~external_store ~now_ms ~invite_lifetime_ms plan
;;
