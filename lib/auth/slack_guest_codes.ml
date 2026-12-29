(* See the interface. *)

open Authz_types
open Result.Syntax

let is_invitation = Slack_control_code.contains Guest
let lifetime = Ptime.Span.of_int_s (24 * 60 * 60)
let filename = "slack-guest-codes.json"

module Invitation_id = Authz_id.Make ()

type invitation =
  { id : Invitation_id.t
  ; issued_at : Ptime.t
  }

type issued = { invitation : invitation; code : string }

(* The label keeps a digest from being the SHA-256 of any other protocol's
   text. A code holds 16 random bytes, so its digest needs no key. *)
module Digest : sig
  type t

  val of_code : string -> t
  val of_hex : string -> t option
  val to_hex : t -> string
  val equal : t -> t -> bool
end = struct
  type t = string

  let label = "masc-slack-guest-code-v1\n"
  let hex_length = 2 * Agent_core_sha256.digest_size
  let of_code code = Agent_core_sha256.hex (label ^ code)

  let is_lower_hex = function
    | '0' .. '9' | 'a' .. 'f' -> true
    | _ -> false
  ;;

  let of_hex text =
    if String.length text = hex_length && String.for_all is_lower_hex text then Some text else None
  ;;

  let to_hex t = t
  let equal = Eqaf.equal
end

type entry =
  { digest : Digest.t
  ; author : User_id.t
  ; owner_link : Authz_record.Hash.t
  ; engine_name : Engine_name.t
  ; invitation : invitation
  }

type store = { base_path : string }

let in_workspace ~base_path = { base_path }

type storage_error =
  | Unreadable of string
  | Not_saved of Authz_local_operator.write_error

let storage_error_to_string = function
  | Unreadable detail -> Printf.sprintf "%s was not read: %s" filename detail
  | Not_saved error -> Authz_local_operator.write_error_to_string error
;;

type issue_error =
  | Reference_refused of Authz_id.error
  | Storage of storage_error

(* ---- the file ---- *)

(* The file keeps milliseconds, and so does an invitation from its issue on:
   its time is the same before and after a restart. *)
let fraction_digits = 3

let entry_to_json { digest; author; owner_link; engine_name; invitation = { id; issued_at } } =
  `Assoc
    [ "code_digest", `String (Digest.to_hex digest)
    ; "invitation_id", `String (Invitation_id.to_string id)
    ; "issued_at", `String (Ptime.to_rfc3339 ~frac_s:fraction_digits ~tz_offset_s:0 issued_at)
    ; "author", `String (User_id.to_string author)
    ; "owner_link", `String (Authz_record.Hash.to_hex owner_link)
    ; "engine_name", `String (Engine_name.to_string engine_name)
    ]
;;

let entry_of_json (json : Yojson.Safe.t) =
  match json with
  | `Assoc
      [ "code_digest", `String digest
      ; "invitation_id", `String id
      ; "issued_at", `String issued_at
      ; "author", `String author
      ; "owner_link", `String owner_link
      ; "engine_name", `String engine_name
      ] ->
    let named name read =
      Result.map_error (fun error -> name ^ ": " ^ Authz_id.error_to_string error) read
    in
    let* digest =
      Option.to_result ~none:"code_digest is not 64 lowercase hex characters" (Digest.of_hex digest)
    in
    let* id = named "invitation_id" (Invitation_id.of_string id) in
    let* issued_at =
      match Ptime.of_rfc3339 ~strict:true issued_at with
      | Ok (instant, _, _) -> Ok instant
      | Error (`RFC3339 _) -> Error "issued_at is not an RFC 3339 time"
    in
    let* author = named "author" (User_id.of_string author) in
    let* owner_link =
      Option.to_result ~none:"owner_link is not a record hash" (Authz_record.Hash.of_hex owner_link)
    in
    let* engine_name = named "engine_name" (Engine_name.of_string engine_name) in
    Ok { digest; author; owner_link; engine_name; invitation = { id; issued_at } }
  | _ ->
    Error "an invitation is not {code_digest, invitation_id, issued_at, author, owner_link, engine_name}"
;;

let entries_of_text text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> Error ("it is not JSON: " ^ detail)
  | `Assoc [ "invitations", `List rows ] -> Masc_result_list.map entry_of_json rows
  | _ -> Error "it is not {invitations}"
;;

let read store =
  match Authz_local_operator.read_private_file ~base_path:store.base_path ~filename with
  | Error detail -> Error (Unreadable detail)
  | Ok None -> Ok []
  | Ok (Some text) -> Result.map_error (fun detail -> Unreadable detail) (entries_of_text text)
;;

let save store entries =
  let text =
    Yojson.Safe.to_string (`Assoc [ "invitations", `List (List.map entry_to_json entries) ])
  in
  match Authz_local_operator.write_private_file ~base_path:store.base_path ~filename text with
  | Ok (_ : string) -> Ok ()
  | Error error -> Error (Not_saved error)
;;

(* ---- what a code does ---- *)

let phase ~now entry =
  let age = Ptime.diff now entry.invitation.issued_at in
  if Ptime.Span.compare age lifetime >= 0 then Connector_laws.Absent_code
  else if Ptime.Span.compare age Ptime.Span.zero < 0 then Before_issue
  else Live_code
;;

let unexpired ~now entries =
  List.filter (fun entry -> phase ~now entry <> Connector_laws.Absent_code) entries
;;

let owner_scope ~owner_link ~author ~engine_name entry =
  if Engine_name.equal entry.engine_name engine_name
     && User_id.equal entry.author author
     && Authz_record.Hash.equal entry.owner_link owner_link
  then Connector_laws.Same_owner
  else Outside_scope
;;

(* One lock for every change: a change reads the file, decides and replaces
   it, and two changes must not start from the same file. A reader needs no
   lock, because the file is replaced whole. *)
let changing = Cross_context_mutex.create ()

let issue store ~now ~owner_link ~author ~engine_name =
  let code = Slack_control_code.draw Guest in
  let* id =
    Invitation_id.of_string (Random_id.hex ~bytes:16)
    |> Result.map_error (fun error -> Reference_refused error)
  in
  let invitation = { id; issued_at = Ptime.truncate ~frac_s:fraction_digits now } in
  let entry = { digest = Digest.of_code code; author; owner_link; engine_name; invitation } in
  Cross_context_mutex.with_durable_lock changing (fun () ->
    let* entries = read store in
    save store (entry :: unexpired ~now entries))
  |> Result.map (fun () -> { invitation; code })
  |> Result.map_error (fun error -> Storage error)
;;

let pending store ~now ~owner_link ~author ~engine_name =
  let newest a b =
    let time = Ptime.compare b.issued_at a.issued_at in
    if time = 0 then Invitation_id.compare a.id b.id else time
  in
  let* entries = read store in
  entries
  |> List.filter_map (fun entry ->
    let scope = owner_scope ~owner_link ~author ~engine_name entry in
    match fst (Connector_laws.code_step (phase ~now entry) scope List_code) with
    | Listed_code -> Some entry.invitation
    | Hidden_code | Withdrawn_code | Spent_code -> None)
  |> List.sort newest
  |> Result.ok
;;

(* The only transition that ends a code. The file without it is in place
   before the caller hears that it ended, so a restart cannot bring it back. *)
let end_code store ~now ~named ~scope ~request =
  Cross_context_mutex.with_durable_lock changing (fun () ->
    let* entries = read store in
    match List.find_opt named entries with
    | None -> Ok None
    | Some entry ->
      (match fst (Connector_laws.code_step (phase ~now entry) (scope entry) request) with
       | Withdrawn_code | Spent_code ->
         let left = List.filter (fun other -> not (named other)) entries in
         let* () = save store (unexpired ~now left) in
         Ok (Some entry)
       | Hidden_code | Listed_code -> Ok None))
;;

let withdraw store ~now ~owner_link ~author ~engine_name id =
  end_code
    store
    ~now
    ~named:(fun entry -> Invitation_id.equal entry.invitation.id id)
    ~scope:(owner_scope ~owner_link ~author ~engine_name)
    ~request:Withdraw_code
  |> Result.map Option.is_some
;;

(* Ordinary text never reaches the file: every direct message of a writer the
   Keeper does not answer comes through here. *)
let redeem store ~now ~engine_name text =
  match Slack_control_code.presentation text with
  | None | Some (Alone (Link | Owner) | Embedded (Link | Owner | Guest)) -> Ok None
  | Some (Alone Guest) ->
    let digest = Digest.of_code text in
    end_code
      store
      ~now
      ~named:(fun entry -> Digest.equal entry.digest digest)
      ~scope:(fun entry ->
        if Engine_name.equal entry.engine_name engine_name
        then Connector_laws.Receiving_app
        else Outside_scope)
      ~request:Redeem_code
    |> Result.map (Option.map (fun entry -> entry.author, entry.owner_link))
;;
