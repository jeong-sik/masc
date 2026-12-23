(* Checks for the bodies of the permission set and attachment records: the
   bytes they write, that they read back what they wrote, and the ways a body
   fails to be one. No files, clock, or network. *)

open Authz_types
module E = Authz_permission_set_event
module A = Authz_permission_set_attachment_event

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture id rejected by Authz_id"
;;

let set_of text = get (Permission_set_id.of_string text)
let user_of text = get (User_id.of_string text)
let read_only = set_of "ps-1"
let carol = user_of "user-3"

let name_of text =
  match E.Name.of_string text with
  | Ok name -> name
  | Error error -> Alcotest.failf "fixture name refused: %s" (E.Name.error_to_string error)
;;

let definition ?(name = "read only") ?(permissions = [ Masc_domain.CanReadState ]) ?scope () =
  let scope =
    match scope with
    | Some scope -> scope
    | None -> { E.runtimes = Runtime_scope.all; allowed_effects = Effect_scope.all }
  in
  { E.name = name_of name; permissions = E.Permissions.of_list permissions; scope }
;;

let created = E.Created { permission_set_id = read_only; definition = definition () }

let narrow_scope =
  { E.runtimes = Runtime_scope.only (Runtime_id.Set.singleton (get (Runtime_id.of_string "r-1")))
  ; allowed_effects = Effect_scope.only (Effect.Set.singleton Effect.Read_state)
  }
;;

let revised =
  E.Revised
    { permission_set_id = read_only
    ; definition =
        definition
          ~name:"keeper operation"
          ~permissions:[ Masc_domain.CanVote; Masc_domain.CanReadState; Masc_domain.CanReadState ]
          ~scope:narrow_scope
          ()
    }
;;

let deleted = E.Deleted { permission_set_id = read_only }
let attached = A.Attached { user_id = carol; permission_set_id = read_only }
let detached = A.Detached { user_id = carol }

let body_of_json json =
  match Authz_body.of_yojson json with
  | Ok body -> body
  | Error error -> Alcotest.failf "fixture body refused: %s" (Authz_body.error_to_string error)
;;

let body_exn = function
  | Ok body -> body
  | Error error -> Alcotest.failf "the body was refused: %s" (Authz_body.error_to_string error)
;;

let the_bytes_of_a_record () =
  Alcotest.(check string)
    "created"
    {|{"event":"created","permission_set_id":"ps-1","name":"read only","permissions":["CanReadState"],"scope":{"runtimes":"all","channels":"all","allowed_effects":"all"}}|}
    (Authz_body.to_string (body_exn (E.to_body created)));
  Alcotest.(check string)
    "revised, repeats dropped and in the canonical order"
    {|{"event":"revised","permission_set_id":"ps-1","name":"keeper operation","permissions":["CanReadState","CanVote"],"scope":{"runtimes":["r-1"],"channels":"all","allowed_effects":["read_state"]}}|}
    (Authz_body.to_string (body_exn (E.to_body revised)));
  Alcotest.(check string)
    "deleted"
    {|{"event":"deleted","permission_set_id":"ps-1"}|}
    (Authz_body.to_string (body_exn (E.to_body deleted)));
  Alcotest.(check string)
    "attached"
    {|{"event":"attached","user_id":"user-3","permission_set_id":"ps-1"}|}
    (Authz_body.to_string (body_exn (A.to_body attached)));
  Alcotest.(check string)
    "detached"
    {|{"event":"detached","user_id":"user-3"}|}
    (Authz_body.to_string (body_exn (A.to_body detached)))
;;

let a_record_reads_back () =
  List.iter
    (fun (label, event) ->
      match E.of_body (body_exn (E.to_body event)) with
      | Ok back -> Alcotest.(check bool) label true (E.to_body event = E.to_body back)
      | Error error -> Alcotest.failf "%s: %s" label (E.error_to_string error))
    [ "created", created; "revised", revised; "deleted", deleted ];
  List.iter
    (fun (label, event) ->
      match A.of_body (body_exn (A.to_body event)) with
      | Ok back -> Alcotest.(check bool) label true (event = back)
      | Error error -> Alcotest.failf "%s: %s" label (A.error_to_string error))
    [ "attached", attached; "detached", detached ]
;;

let names () =
  let refused text expected =
    match E.Name.of_string text with
    | Ok (_ : E.Name.t) -> Alcotest.failf "%S was taken as a name" text
    | Error error ->
      Alcotest.(check string) text (E.Name.error_to_string expected) (E.Name.error_to_string error)
  in
  refused "" E.Name.Empty;
  refused " read only" E.Name.Untrimmed;
  refused "read\nonly" (E.Name.Control_character { index = 4 });
  Alcotest.(check string) "a Korean name" "읽기만" (E.Name.to_string (name_of "읽기만"))
;;

let set_body ?(name = `String "read only") ?(permissions = `List [ `String "CanReadState" ]) ?(channels = `String "all") () =
  `Assoc
    [ "event", `String "created"
    ; "permission_set_id", `String "ps-1"
    ; "name", name
    ; "permissions", permissions
    ; "scope", `Assoc [ "runtimes", `String "all"; "channels", channels; "allowed_effects", `String "all" ]
    ]
;;

let refused_sets () =
  List.iter
    (fun (label, json, expected) ->
      match E.of_body (body_of_json json) with
      | Ok (_ : E.t) -> Alcotest.failf "%s: read as a set" label
      | Error error ->
        Alcotest.(check string) label (E.error_to_string expected) (E.error_to_string error))
    [ "not an object", `List [], E.Not_an_object
    ; "an unknown event", `Assoc [ "event", `String "renamed" ], E.Unknown_event "renamed"
    ; ( "deleted with a member more"
      , `Assoc [ "event", `String "deleted"; "permission_set_id", `String "ps-1"; "name", `String "x" ]
      , E.Wrong_members )
    ; "a name that is a number", set_body ~name:(`Int 1) (), E.Wrong_members
    ; "an untrimmed name", set_body ~name:(`String "read only ") (), E.Invalid_name E.Name.Untrimmed
    ; ( "an unknown permission"
      , set_body ~permissions:(`List [ `String "CanFly" ]) ()
      , E.Unknown_permission "CanFly" )
    ; ( "a repeated permission"
      , set_body ~permissions:(`List [ `String "CanReadState"; `String "CanReadState" ]) ()
      , E.Permissions_out_of_order )
    ; ( "permissions out of order"
      , set_body ~permissions:(`List [ `String "CanVote"; `String "CanReadState" ]) ()
      , E.Permissions_out_of_order )
    ; "a scope that limits channels", set_body ~channels:(`List [ `String "direct" ]) (), E.Channels_not_all
    ]
;;

let refused_attachments () =
  List.iter
    (fun (label, json, expected) ->
      match A.of_body (body_of_json json) with
      | Ok (_ : A.t) -> Alcotest.failf "%s: read as an attachment" label
      | Error error ->
        Alcotest.(check string) label (A.error_to_string expected) (A.error_to_string error))
    [ "not an object", `String "attached", A.Not_an_object
    ; "an unknown event", `Assoc [ "event", `String "moved" ], A.Unknown_event "moved"
    ; ( "attached without a set"
      , `Assoc [ "event", `String "attached"; "user_id", `String "user-3" ]
      , A.Wrong_members )
    ; ( "detached with a bad user id"
      , `Assoc [ "event", `String "detached"; "user_id", `String ".." ]
      , A.Invalid_user_id Authz_id.Path_segment )
    ]
;;

let () =
  Alcotest.run
    "authz_permission_set_event"
    [ ( "body"
      , [ Alcotest.test_case "the bytes of a record" `Quick the_bytes_of_a_record
        ; Alcotest.test_case "a record reads back" `Quick a_record_reads_back
        ; Alcotest.test_case "names" `Quick names
        ] )
    ; ( "refused"
      , [ Alcotest.test_case "bodies that are not a set record" `Quick refused_sets
        ; Alcotest.test_case "bodies that are not an attachment record" `Quick refused_attachments
        ] )
    ]
;;
