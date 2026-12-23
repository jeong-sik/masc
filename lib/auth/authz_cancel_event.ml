(* See the interface. *)

open Authz_records

open Result.Syntax

type t =
  { aborted : Authz_record.Hash.t
  ; subject : Subject.t
  }

let equal a b = Authz_record.Hash.equal a.aborted b.aborted && Subject.equal a.subject b.subject

let to_body { aborted; subject } =
  let* aborted = Authz_body.string (Authz_record.Hash.to_hex aborted) in
  let* subject = Authz_subject_body.to_body subject in
  Authz_body.object_ [ "aborted", aborted; "subject", subject ]
;;

type error =
  | Not_an_object
  | Wrong_members
  | Invalid_aborted
  | Invalid_subject

let error_to_string = function
  | Not_an_object -> "the body of a revocation cancel is an object"
  | Wrong_members ->
    "a revocation cancel has the members aborted, a string, and subject, an object, in this order"
  | Invalid_aborted -> "the aborted digest is not 64 lowercase hex characters"
  | Invalid_subject -> "the subject is not one of the shapes of a subject"
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object [ ("aborted", aborted); ("subject", subject) ] ->
    (match Authz_body.string_value aborted, subject with
     | Some hex, Authz_body.Object _ ->
       (match Authz_record.Hash.of_hex hex, Authz_subject_body.of_body subject with
        | None, (None | Some _) -> Error Invalid_aborted
        | Some _, None -> Error Invalid_subject
        | Some aborted, Some subject -> Ok { aborted; subject })
     | ( None
       , ( Authz_body.Null
         | Authz_body.Bool _
         | Authz_body.Int _
         | Authz_body.String _
         | Authz_body.List _
         | Authz_body.Object _ ) )
     | ( Some _
       , (Authz_body.Null | Authz_body.Bool _ | Authz_body.Int _ | Authz_body.String _ | Authz_body.List _) ) ->
       Error Wrong_members)
  | Authz_body.Object _ -> Error Wrong_members
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.List _ -> Error Not_an_object
;;
