(* See the interface. *)

module T = Authz_types

open Result.Syntax

type credential =
  | Session of T.Session_id.t
  | Pat of T.Pat_id.t
  | Service_credential of T.Service_credential_id.t
  | Player_credential of T.Player_credential_id.t

type use =
  { at_ms : int
  ; client : string option
  }

(* How the file names a credential. An id is unique within its kind, so the two
   together order the credentials as well. *)
let kind_and_id = function
  | Session id -> "session", T.Session_id.to_string id
  | Pat id -> "pat", T.Pat_id.to_string id
  | Service_credential id -> "service_credential", T.Service_credential_id.to_string id
  | Player_credential id -> "player_credential", T.Player_credential_id.to_string id
;;

let credential_of ~kind ~id =
  let read of_string credential =
    match of_string id with
    | Ok id -> Ok (credential id)
    | Error error ->
      Error (Printf.sprintf "the id of a %s is refused: %s" kind (Authz_id.error_to_string error))
  in
  match kind with
  | "session" -> read T.Session_id.of_string (fun id -> Session id)
  | "pat" -> read T.Pat_id.of_string (fun id -> Pat id)
  | "service_credential" ->
    read T.Service_credential_id.of_string (fun id -> Service_credential id)
  | "player_credential" -> read T.Player_credential_id.of_string (fun id -> Player_credential id)
  | _ -> Error (Printf.sprintf "%S is not a kind of credential" kind)
;;

module Uses = Map.Make (struct
    type t = credential

    let compare left right =
      let left_kind, left_id = kind_and_id left in
      let right_kind, right_id = kind_and_id right in
      match String.compare left_kind right_kind with
      | 0 -> String.compare left_id right_id
      | order -> order
    ;;
  end)

type recorded =
  { since_ms : int option
  ; uses : use Uses.t
  }

type t = recorded Atomic.t

let create () = Atomic.make { since_ms = None; uses = Uses.empty }

let start t ~now_ms =
  Atomic_util.update t (fun recorded ->
    match recorded.since_ms with
    | Some (_ : int) -> recorded
    | None -> { recorded with since_ms = Some now_ms })
;;

let since_ms t = (Atomic.get t).since_ms

let note t credential use =
  Atomic_util.update t (fun recorded ->
    { recorded with uses = Uses.add credential use recorded.uses })
;;

let find t credential = Uses.find_opt credential (Atomic.get t).uses

let listed (state : Authz_state.t) ~now_ms = function
  | Session id -> Result.is_ok (Authz_session_state.find_active state.sessions id ~now_ms)
  | Pat id ->
    (match Authz_pat_state.find state.pats id with
     | None -> false
     | Some (pat : Authz_pat_state.pat) ->
       not (Authz_principal_state.is_deleted state.principals pat.user_id))
  | Service_credential id ->
    Result.is_ok (Authz_service_credential_state.find_active state.service_credentials id)
  | Player_credential id ->
    Result.is_ok (Authz_player_credential_state.find_active state.player_credentials id ~now_ms)
;;

let forget_unlisted t state ~now_ms =
  Atomic_util.update t (fun recorded ->
    { recorded with
      uses =
        Uses.filter (fun credential (_ : use) -> listed state ~now_ms credential) recorded.uses
    })
;;

let use_to_json (credential, { at_ms; client }) =
  let kind, id = kind_and_id credential in
  `Assoc
    [ "kind", `String kind
    ; "id", `String id
    ; "at_ms", `Int at_ms
    ; ( "client"
      , match client with
        | None -> `Null
        | Some client -> `String client )
    ]
;;

let to_string t =
  let { since_ms; uses } = Atomic.get t in
  Yojson.Safe.to_string
    (`Assoc
        [ ( "since_ms"
          , match since_ms with
            | None -> `Null
            | Some since_ms -> `Int since_ms )
        ; "uses", `List (List.map use_to_json (Uses.bindings uses))
        ])
;;

let use_of_json (json : Yojson.Safe.t) =
  match json with
  | `Assoc
      [ "kind", `String kind
      ; "id", `String id
      ; "at_ms", `Int at_ms
      ; "client", ((`Null | `String _) as client)
      ] ->
    let* credential = credential_of ~kind ~id in
    let client =
      match client with
      | `Null -> None
      | `String client -> Some client
    in
    Ok (credential, { at_ms; client })
  | _ -> Error "a use is not {kind, id, at_ms, client}"
;;

let recorded_of_json (json : Yojson.Safe.t) =
  match json with
  | `Assoc [ "since_ms", ((`Null | `Int _) as since_ms); "uses", `List uses ] ->
    let since_ms =
      match since_ms with
      | `Null -> None
      | `Int since_ms -> Some since_ms
    in
    let* uses =
      List.fold_left
        (fun read json ->
          let* uses = read in
          let* credential, use = use_of_json json in
          Ok (Uses.add credential use uses))
        (Ok Uses.empty)
        uses
    in
    Ok { since_ms; uses }
  | _ -> Error "the text is not {since_ms, uses}"
;;

let restore t text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> Error ("the text is not JSON: " ^ detail)
  | json ->
    let* recorded = recorded_of_json json in
    Atomic.set t recorded;
    Ok ()
;;
