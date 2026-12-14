(* This is the line format of the authorization log, and
   its writer-side check says which author may write which record. A record
   that gets past it is a grant, revocation, or principal that the whole
   system will treat as true. *)

open Authz_types
open Authz_records

module Hash = struct
  type t = string

  let hex_length = Agent_core_sha256.digest_size * 2
  let genesis = String.make hex_length '0'

  let is_lower_hex = function
    | '0' .. '9' | 'a' .. 'f' -> true
    | _ -> false
  ;;

  let of_hex s =
    if String.length s = hex_length && String.for_all is_lower_hex s then Some s else None
  ;;

  let to_hex t = t
  let equal = String.equal
  let compare = String.compare
end

module Kind = struct
  type t =
    | Runtime_grant
    | Delegate_policy
    | Principal
    | Internal_service_credential
    | Player_credential
    | Permission_revocation
    | Trigger_evidence
    | Lease_terminal_evidence
    | Preauthorized_expiry
    | Local_recovery
    | Mode_event
    | Invite
    | Admission
    | Admin_assignment
    | Revocation_cancel
    | Registration
    | Session
    | Pat
    | Provider_account
    | Runtime
    | Keeper
    | Operator_keeper
    | Purge
    | Permission_set
    | Permission_set_attachment
    | Slack_link
    | Slack_guest

  let all =
    [ Runtime_grant
    ; Delegate_policy
    ; Principal
    ; Internal_service_credential
    ; Player_credential
    ; Permission_revocation
    ; Trigger_evidence
    ; Lease_terminal_evidence
    ; Preauthorized_expiry
    ; Local_recovery
    ; Mode_event
    ; Invite
    ; Admission
    ; Admin_assignment
    ; Revocation_cancel
    ; Registration
    ; Session
    ; Pat
    ; Provider_account
    ; Runtime
    ; Keeper
    ; Operator_keeper
    ; Purge
    ; Permission_set
    ; Permission_set_attachment
    ; Slack_link
    ; Slack_guest
    ]
  ;;

  let to_string = function
    | Runtime_grant -> "runtime_grant"
    | Delegate_policy -> "delegate_policy"
    | Principal -> "principal"
    | Internal_service_credential -> "internal_service_credential"
    | Player_credential -> "player_credential"
    | Permission_revocation -> "permission_revocation"
    | Trigger_evidence -> "trigger_evidence"
    | Lease_terminal_evidence -> "lease_terminal_evidence"
    | Preauthorized_expiry -> "preauthorized_expiry"
    | Local_recovery -> "local_recovery"
    | Mode_event -> "mode_event"
    | Invite -> "invite"
    | Admission -> "admission"
    | Admin_assignment -> "admin_assignment"
    | Revocation_cancel -> "revocation_cancel"
    | Registration -> "registration"
    | Session -> "session"
    | Pat -> "pat"
    | Provider_account -> "provider_account"
    | Runtime -> "runtime"
    | Keeper -> "keeper"
    | Operator_keeper -> "operator_keeper"
    | Purge -> "purge"
    | Permission_set -> "permission_set"
    | Permission_set_attachment -> "permission_set_attachment"
    | Slack_link -> "slack_link"
    | Slack_guest -> "slack_guest"
  ;;

  let of_string label = List.find_opt (fun kind -> String.equal (to_string kind) label) all
end

(* The kinds of author, without the principal an authenticated one carries. *)
type writer =
  | Authenticated_principal
  | Host_operator
  | Cron
  | Maintenance

let writer_of : Author.t -> writer = function
  | Author.Authenticated _ -> Authenticated_principal
  | Author.Local_operator -> Host_operator
  | Author.System_cron -> Cron
  | Author.System_maintenance -> Maintenance
;;

(* Design 6.3. The local operator writes recovery records, mode events, and
   invites. An invite is also written by an authenticated principal; which one
   may is for the state to say ({!Authz_state}), as it needs the Admins. A
   mode event is a [Fresh_bootstrap], which design 6.3 gives to the local
   operator, or an [Off] or a [Reactivate], whose writer the design leaves to
   the layer that switches the mode (F3). That layer adds a kind if the writer
   of those two is not the local operator. A purge is started by the person
   who owns its target and ended by the system maintenance, which deletes the
   target (design 8.5, plan S1b-3c). *)
let writers : Kind.t -> writer list = function
  | Kind.Runtime_grant
  | Kind.Delegate_policy
  | Kind.Principal
  | Kind.Permission_revocation
  | Kind.Admission
  | Kind.Admin_assignment
  | Kind.Revocation_cancel
  | Kind.Registration
  | Kind.Session
  | Kind.Pat
  | Kind.Provider_account
  | Kind.Runtime
  | Kind.Keeper
  | Kind.Slack_link
  | Kind.Slack_guest -> [ Authenticated_principal ]
  | Kind.Trigger_evidence -> [ Cron ]
  | Kind.Lease_terminal_evidence | Kind.Preauthorized_expiry -> [ Maintenance ]
  | Kind.Local_recovery | Kind.Mode_event | Kind.Internal_service_credential ->
    [ Host_operator ]
  | Kind.Operator_keeper | Kind.Player_credential ->
    [ Host_operator; Authenticated_principal ]
  | Kind.Invite -> [ Host_operator; Authenticated_principal ]
  | Kind.Purge -> [ Authenticated_principal; Maintenance ]
  | Kind.Permission_set | Kind.Permission_set_attachment -> [ Authenticated_principal ]
;;

(* A Service principal never writes an operator Keeper, a guest Player
   credential, or a permission set record. [writers] names kinds of author and cannot
   tell a Human from a Service, so those exclusions are listed here. *)
let service_author = function
  | Author.Authenticated (Principal.Human _) -> false
  | Author.Authenticated (Principal.Service _) -> true
  | Author.Local_operator -> false
  | Author.System_cron -> false
  | Author.System_maintenance -> false
;;

let human_only_kinds =
  [ Kind.Operator_keeper
  ; Kind.Player_credential
  ; Kind.Permission_set
  ; Kind.Permission_set_attachment
  ]
;;

let admits kind author =
  List.mem (writer_of author) (writers kind)
  && not (service_author author && List.mem kind human_only_kinds)
;;

(* The text of an author. Every string goes through [Authz_body.string_literal],
   the one escape function of the log, even though an identifier has no
   character that needs one. *)
let principal_text = function
  | Principal.Human id ->
    {|{"type":"human","id":|} ^ Authz_body.string_literal (User_id.to_string id) ^ "}"
  | Principal.Service id ->
    {|{"type":"service","id":|} ^ Authz_body.string_literal (Service_id.to_string id) ^ "}"
;;

let author_text = function
  | Author.Authenticated principal ->
    {|{"type":"authenticated","principal":|} ^ principal_text principal ^ "}"
  | Author.Local_operator -> {|{"type":"local_operator"}|}
  | Author.System_cron -> {|{"type":"system_cron"}|}
  | Author.System_maintenance -> {|{"type":"system_maintenance"}|}
;;

let principal_of_json = function
  | `Assoc [ ("type", `String "human"); ("id", `String id) ] ->
    Option.map (fun id -> Principal.Human id) (Result.to_option (User_id.of_string id))
  | `Assoc [ ("type", `String "service"); ("id", `String id) ] ->
    Option.map (fun id -> Principal.Service id) (Result.to_option (Service_id.of_string id))
  | _ -> None
;;

let author_of_json = function
  | `Assoc [ ("type", `String "authenticated"); ("principal", principal) ] ->
    Option.map (fun principal -> Author.Authenticated principal) (principal_of_json principal)
  | `Assoc [ ("type", `String "local_operator") ] -> Some Author.Local_operator
  | `Assoc [ ("type", `String "system_cron") ] -> Some Author.System_cron
  | `Assoc [ ("type", `String "system_maintenance") ] -> Some Author.System_maintenance
  | _ -> None
;;

type head =
  { next_seq : int
  ; head_hash : Hash.t
  }

let genesis = { next_seq = 1; head_hash = Hash.genesis }
let next_seq head = head.next_seq
let head_hash head = head.head_hash

type t =
  { seq : int
  ; previous_hash : Hash.t
  ; at_ms : int
  ; author : Author.t
  ; kind : Kind.t
  ; body : Authz_body.t
  ; closes : Hash.t list
  ; hash : Hash.t
  }

let head_after record = { next_seq = record.seq + 1; head_hash = record.hash }

(* The digests a record closes, as the member that follows the body. A record
   that closes nothing has no such member, so its line is the line of a record
   from before the member existed. *)
let closes_text = function
  | [] -> ""
  | closes ->
    {|,"closes":[|}
    ^ String.concat "," (List.map (fun hash -> Authz_body.string_literal (Hash.to_hex hash)) closes)
    ^ "]"
;;

(* One value has one line: the digests in ascending order, each once. *)
let canonical_closes closes = List.sort_uniq Hash.compare closes

(* The line without its last member and its closing brace. The hash covers this
   text with the closing brace added back, so a line is this text, then
   [,"hash":"<hex>"}]. *)
let unsigned_text ~seq ~previous_hash ~at_ms ~author ~kind ~body ~closes =
  String.concat
    ""
    [ {|{"seq":|}
    ; string_of_int seq
    ; {|,"previous_hash":|}
    ; Authz_body.string_literal (Hash.to_hex previous_hash)
    ; {|,"at_ms":|}
    ; string_of_int at_ms
    ; {|,"author":|}
    ; author_text author
    ; {|,"kind":|}
    ; Authz_body.string_literal (Kind.to_string kind)
    ; {|,"body":|}
    ; Authz_body.to_string body
    ; closes_text closes
    ]
;;

(* Keeps a record hash from being valid as a digest in any other protocol. *)
let hash_domain = "masc-authz-record-v1\n"

let hash_of unsigned : Hash.t =
  Agent_core_sha256.to_hex (Agent_core_sha256.digest_string (hash_domain ^ unsigned ^ "}"))
;;

type make_error =
  | Author_not_admitted of
      { kind : Kind.t
      ; author : Author.t
      }

let make ~head ~at_ms ~author ~kind ~body =
  if not (admits kind author)
  then Error (Author_not_admitted { kind; author })
  else (
    let seq = head.next_seq in
    let previous_hash = head.head_hash in
    let closes = [] in
    let hash = hash_of (unsigned_text ~seq ~previous_hash ~at_ms ~author ~kind ~body ~closes) in
    Ok { seq; previous_hash; at_ms; author; kind; body; closes; hash })
;;

let closing record ~closes =
  let closes = canonical_closes closes in
  let hash =
    hash_of
      (unsigned_text
         ~seq:record.seq
         ~previous_hash:record.previous_hash
         ~at_ms:record.at_ms
         ~author:record.author
         ~kind:record.kind
         ~body:record.body
         ~closes)
  in
  { record with closes; hash }
;;

type decode_error =
  | Not_json
  | Unexpected_shape
  | Unknown_kind of string
  | Invalid_author
  | Invalid_hash
  | Invalid_closes
  | Seq_mismatch of { expected : int; actual : int }
  | Previous_hash_mismatch
  | Author_not_admitted_to_write of { kind : Kind.t; author : Author.t }
  | Invalid_body of Authz_body.error
  | Hash_mismatch
  | Non_canonical

let decode_error_to_string = function
  | Not_json -> "not json"
  | Unexpected_shape -> "not exactly the fields of a record, in order"
  | Unknown_kind label -> Printf.sprintf "unknown kind %S" label
  | Invalid_author -> "author is not one of the known shapes"
  | Invalid_hash -> "hash is not 64 lowercase hex characters"
  | Invalid_closes -> "closes is not a list of 64 lowercase hex characters"
  | Seq_mismatch { expected; actual } ->
    Printf.sprintf "seq is %d where %d was expected" actual expected
  | Previous_hash_mismatch -> "previous_hash is not the hash of the line before"
  | Author_not_admitted_to_write { kind; author = _ } ->
    Printf.sprintf "the author may not write %s records" (Kind.to_string kind)
  | Invalid_body error -> Printf.sprintf "body: %s" (Authz_body.error_to_string error)
  | Hash_mismatch -> "hash does not match the content"
  | Non_canonical -> "valid record, but not the line this module writes for it"
;;

let to_line record =
  unsigned_text
    ~seq:record.seq
    ~previous_hash:record.previous_hash
    ~at_ms:record.at_ms
    ~author:record.author
    ~kind:record.kind
    ~body:record.body
    ~closes:record.closes
  ^ {|,"hash":|}
  ^ Authz_body.string_literal (Hash.to_hex record.hash)
  ^ "}"
;;

let of_line ~head line =
  let ( let* ) = Result.bind in
  let* json =
    match Yojson.Safe.from_string line with
    | json -> Ok json
    | exception Yojson.Json_error _ -> Error Not_json
  in
  let* seq, previous, at_ms, author_json, kind_label, body, closes_json, hash_hex =
    match json with
    | `Assoc
        [ ("seq", `Int seq)
        ; ("previous_hash", `String previous)
        ; ("at_ms", `Int at_ms)
        ; ("author", author)
        ; ("kind", `String kind)
        ; ("body", body)
        ; ("hash", `String hash)
        ] -> Ok (seq, previous, at_ms, author, kind, body, [], hash)
    | `Assoc
        [ ("seq", `Int seq)
        ; ("previous_hash", `String previous)
        ; ("at_ms", `Int at_ms)
        ; ("author", author)
        ; ("kind", `String kind)
        ; ("body", body)
        ; ("closes", `List (_ :: _ as closes))
        ; ("hash", `String hash)
        ] -> Ok (seq, previous, at_ms, author, kind, body, closes, hash)
    | _ -> Error Unexpected_shape
  in
  let* kind = Option.to_result ~none:(Unknown_kind kind_label) (Kind.of_string kind_label) in
  let* author = Option.to_result ~none:Invalid_author (author_of_json author_json) in
  let* previous_hash = Option.to_result ~none:Invalid_hash (Hash.of_hex previous) in
  let* hash = Option.to_result ~none:Invalid_hash (Hash.of_hex hash_hex) in
  let* closes =
    List.fold_right
      (fun json closes ->
        let* closes = closes in
        match json with
        | `String hex ->
          Option.to_result ~none:Invalid_closes (Option.map (fun hash -> hash :: closes) (Hash.of_hex hex))
        | _ -> Error Invalid_closes)
      closes_json
      (Ok [])
  in
  let* () =
    if seq = head.next_seq
    then Ok ()
    else Error (Seq_mismatch { expected = head.next_seq; actual = seq })
  in
  let* () =
    if Hash.equal previous_hash head.head_hash then Ok () else Error Previous_hash_mismatch
  in
  let* () =
    if admits kind author then Ok () else Error (Author_not_admitted_to_write { kind; author })
  in
  let* body = Result.map_error (fun error -> Invalid_body error) (Authz_body.of_yojson body) in
  let expected = hash_of (unsigned_text ~seq ~previous_hash ~at_ms ~author ~kind ~body ~closes) in
  let* () = if Hash.equal expected hash then Ok () else Error Hash_mismatch in
  (* A line with digests out of order or twice is not the line of its record. *)
  let record =
    { seq; previous_hash; at_ms; author; kind; body; closes = canonical_closes closes; hash }
  in
  if String.equal (to_line record) line then Ok record else Error Non_canonical
;;
