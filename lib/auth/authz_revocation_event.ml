(* See the interface. *)

open Authz_records

open Result.Syntax

type t = { subject : Subject.t }

let equal a b = Subject.equal a.subject b.subject

let to_body { subject } =
  let* subject = Authz_subject_body.to_body subject in
  Authz_body.object_ [ "subject", subject ]
;;

type error =
  | Not_an_object
  | Wrong_members
  | Invalid_subject

let error_to_string = function
  | Not_an_object -> "the body of a permission revocation is an object"
  | Wrong_members -> "a permission revocation has only the member subject, an object"
  | Invalid_subject -> "the subject is not one of the shapes of a subject"
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object [ ("subject", (Authz_body.Object _ as subject)) ] ->
    (match Authz_subject_body.of_body subject with
     | Some subject -> Ok { subject }
     | None -> Error Invalid_subject)
  | Authz_body.Object _ -> Error Wrong_members
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.List _ -> Error Not_an_object
;;
