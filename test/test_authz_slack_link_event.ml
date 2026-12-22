(* Checks for the body of a Slack link record: the bytes it writes, that it
   reads back what it wrote, every way a body fails to be one, the Slack ids
   it accepts, and a record that carries it. No files, clock, or network. *)

open Authz_types
module E = Authz_slack_link_event

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture id rejected"
;;

let link_of text = get (Slack_link_id.of_string text)
let first = link_of "link-1"
let alice = get (User_id.of_string "alice")
let team = get (Slack_team_id.of_string "T0TEAM1")
let slack_alice = get (Slack_user_id.of_string "U0ALICE1")

let linked ?(link_id = first) ?(user_id = alice) ?(team_id = team) ?(slack_user_id = slack_alice) () =
  E.Linked { link_id; user_id; team_id; slack_user_id }
;;

let unlinked = E.Unlinked { link_id = first }

let body_of_json json =
  match Authz_body.of_yojson json with
  | Ok body -> body
  | Error error -> Alcotest.failf "fixture body refused: %s" (Authz_body.error_to_string error)
;;

let to_body_exn t =
  match E.to_body t with
  | Ok body -> body
  | Error error -> Alcotest.failf "the body was refused: %s" (Authz_body.error_to_string error)
;;

let id_error_name : Authz_id.error -> string = function
  | Authz_id.Empty -> "empty"
  | Authz_id.Too_long -> "too long"
  | Authz_id.Invalid_byte { index } -> Printf.sprintf "invalid byte %d" index
  | Authz_id.Path_segment -> "path segment"
;;

(* ---- the Slack ids ---- *)

(* Slack writes its ids in capital ASCII letters and digits, up to 64 bytes
   here. Both kinds of id read the same way. *)
let slack_ids () =
  let read of_string text =
    match of_string text with
    | Ok _ -> "ok"
    | Error error -> id_error_name error
  in
  List.iter
    (fun (name, text, expected) ->
      Alcotest.(check string) ("team: " ^ name) expected (read Slack_team_id.of_string text);
      Alcotest.(check string) ("user: " ^ name) expected (read Slack_user_id.of_string text))
    [ "a team", "T0TEAM1", "ok"
    ; "an Enterprise Grid org", "E0ORG1", "ok"
    ; "a user", "U0ALICE1", "ok"
    ; "the longest", String.make 64 'U', "ok"
    ; "one byte", "W", "ok"
    ; "empty", "", "empty"
    ; "one byte too long", String.make 65 'U', "too long"
    ; "lower case", "u0alice1", "invalid byte 0"
    ; "lower case inside", "U0Alice1", "invalid byte 3"
    ; "a dash", "U0-ALICE", "invalid byte 2"
    ; "a space", "U0 ALICE", "invalid byte 2"
    ; "a path segment", "..", "invalid byte 0"
    ];
  Alcotest.(check string) "the id reads back" "T0TEAM1" (Slack_team_id.to_string team)
;;

(* ---- the body ---- *)

let bytes_of_the_body () =
  Alcotest.(check string)
    "linked"
    {|{"event":"linked","link_id":"link-1","user_id":"alice","team_id":"T0TEAM1","slack_user_id":"U0ALICE1"}|}
    (Authz_body.to_string (to_body_exn (linked ())));
  Alcotest.(check string)
    "unlinked"
    {|{"event":"unlinked","link_id":"link-1"}|}
    (Authz_body.to_string (to_body_exn unlinked))
;;

let a_body_reads_back () =
  let bodies =
    [ linked ()
    ; linked ~link_id:(link_of "A.b_c:d-e") ()
    ; linked ~link_id:(link_of (String.make Authz_id.max_length 'l')) ()
    ; linked ~team_id:(get (Slack_team_id.of_string "E0ORG1")) ()
    ; linked ~slack_user_id:(get (Slack_user_id.of_string (String.make 64 'W'))) ()
    ; unlinked
    ; E.Unlinked { link_id = link_of "link-2" }
    ]
  in
  List.iter
    (fun t ->
      match E.of_body (to_body_exn t) with
      | Ok back -> Alcotest.(check bool) (Authz_body.to_string (to_body_exn t)) true (E.equal t back)
      | Error error -> Alcotest.failf "refused: %s" (E.error_to_string error))
    bodies
;;

let equality_looks_at_every_member () =
  let t = linked () in
  Alcotest.(check bool) "itself" true (E.equal t t);
  List.iter
    (fun (name, other) -> Alcotest.(check bool) name false (E.equal t other))
    [ "another link", linked ~link_id:(link_of "link-2") ()
    ; "another person", linked ~user_id:(get (User_id.of_string "bob")) ()
    ; "another workspace", linked ~team_id:(get (Slack_team_id.of_string "T0TEAM2")) ()
    ; "another Slack user", linked ~slack_user_id:(get (Slack_user_id.of_string "U0BOB1")) ()
    ; "an unlink", unlinked
    ];
  Alcotest.(check string) "the link of a link" "link-1" (Slack_link_id.to_string (E.link_id t));
  Alcotest.(check string) "the link of an unlink" "link-1" (Slack_link_id.to_string (E.link_id unlinked))
;;

(* ---- the bodies that are not Slack link records ---- *)

let error_name : E.error -> string = function
  | E.Not_an_object -> "not an object"
  | E.Unknown_event label -> Printf.sprintf "unknown event %S" label
  | E.Wrong_members -> "wrong members"
  | E.Invalid_link_id error -> "invalid link id: " ^ id_error_name error
  | E.Invalid_user_id error -> "invalid user id: " ^ id_error_name error
  | E.Invalid_team_id error -> "invalid team id: " ^ id_error_name error
  | E.Invalid_app_id error -> "invalid app: " ^ id_error_name error
  | E.Invalid_keeper error -> "invalid keeper: " ^ id_error_name error
  | E.Invalid_slack_user_id error -> "invalid slack user id: " ^ id_error_name error
;;

let linked_members
  ?(link = `String "link-1")
  ?(user = `String "alice")
  ?(team = `String "T0TEAM1")
  ?(slack_user = `String "U0ALICE1")
  ()
  =
  [ "event", `String "linked"
  ; "link_id", link
  ; "user_id", user
  ; "team_id", team
  ; "slack_user_id", slack_user
  ]
;;

let without name members = List.filter (fun (member, _) -> member <> name) members

let refusals =
  [ "null", `Null, "not an object"
  ; "a string", `String "linked", "not an object"
  ; "a list", `List [ `String "linked" ], "not an object"
  ; "an empty object", `Assoc [], "wrong members"
  ; ( "an owner record cannot adopt the currently installed app"
    , `Assoc [ "event", `String "keeper_owner"; "link_id", `String "link-1"
             ; "user_id", `String "alice"; "team_id", `String "T0TEAM1"
             ; "slack_user_id", `String "U0ALICE1"; "keeper", `String "luna" ]
    , "wrong members" )
  ; ( "event is not first"
    , `Assoc [ "link_id", `String "link-1"; "event", `String "unlinked" ]
    , "wrong members" )
  ; "event is not a string", `Assoc [ "event", `Int 1; "link_id", `String "link-1" ], "wrong members"
  ; ( "an unknown event"
    , `Assoc [ "event", `String "relinked"; "link_id", `String "link-1" ]
    , {|unknown event "relinked"|} )
  ; ( "an event of a session"
    , `Assoc [ "event", `String "revoked"; "link_id", `String "link-1" ]
    , {|unknown event "revoked"|} )
  ; "an event label in another case", `Assoc [ "event", `String "Linked" ], {|unknown event "Linked"|}
  ; "unlinked with no link", `Assoc [ "event", `String "unlinked" ], "wrong members"
  ; ( "unlinked with a person"
    , `Assoc [ "event", `String "unlinked"; "link_id", `String "link-1"; "user_id", `String "alice" ]
    , "wrong members" )
  ; "unlinked with a link that is a number", `Assoc [ "event", `String "unlinked"; "link_id", `Int 1 ], "wrong members"
  ; ( "unlinked with an empty link"
    , `Assoc [ "event", `String "unlinked"; "link_id", `String "" ]
    , "invalid link id: empty" )
  ; "linked with no Slack user", `Assoc (without "slack_user_id" (linked_members ())), "wrong members"
  ; "linked with no team", `Assoc (without "team_id" (linked_members ())), "wrong members"
  ; "linked with its members in another order", `Assoc (List.rev (linked_members ())), "wrong members"
  ; ( "linked with the team and the Slack user swapped"
    , `Assoc
        [ "event", `String "linked"
        ; "link_id", `String "link-1"
        ; "user_id", `String "alice"
        ; "slack_user_id", `String "U0ALICE1"
        ; "team_id", `String "T0TEAM1"
        ]
    , "wrong members" )
  ; "linked with another member", `Assoc (linked_members () @ [ "enterprise_id", `String "E0ORG1" ]), "wrong members"
  ; "linked with a team that is a number", `Assoc (linked_members ~team:(`Int 1) ()), "wrong members"
  ; "linked with a Slack user that is null", `Assoc (linked_members ~slack_user:`Null ()), "wrong members"
  ; "linked with a person that is a list", `Assoc (linked_members ~user:(`List []) ()), "wrong members"
  ; "linked with a link that is a path segment", `Assoc (linked_members ~link:(`String "..") ()), "invalid link id: path segment"
  ; "linked with an empty person", `Assoc (linked_members ~user:(`String "") ()), "invalid user id: empty"
  ; "linked with a lower case team", `Assoc (linked_members ~team:(`String "t0team1") ()), "invalid team id: invalid byte 0"
  ; "linked with an empty team", `Assoc (linked_members ~team:(`String "") ()), "invalid team id: empty"
  ; ( "linked with a Slack user of 65 bytes"
    , `Assoc (linked_members ~slack_user:(`String (String.make 65 'U')) ())
    , "invalid slack user id: too long" )
  ; ( "linked with a lower case Slack user"
    , `Assoc (linked_members ~slack_user:(`String "U0alice1") ())
    , "invalid slack user id: invalid byte 2" )
  ; ( "an invalid link comes before an invalid person"
    , `Assoc (linked_members ~link:(`String "") ~user:(`String "") ())
    , "invalid link id: empty" )
  ; ( "an invalid person comes before an invalid team"
    , `Assoc (linked_members ~user:(`String "") ~team:(`String "") ())
    , "invalid user id: empty" )
  ; ( "an invalid team comes before an invalid Slack user"
    , `Assoc (linked_members ~team:(`String "") ~slack_user:(`String "") ())
    , "invalid team id: empty" )
  ]
;;

let a_body_that_is_not_a_slack_link_record_is_refused () =
  List.iter
    (fun (name, json, expected) ->
      match E.of_body (body_of_json json) with
      | Ok _ -> Alcotest.failf "%s was read as a Slack link record" name
      | Error error -> Alcotest.(check string) name expected (error_name error))
    refusals
;;

(* ---- the body in a record ---- *)

module R = Authz_record

let a_record_carries_the_body () =
  let author = Authz_records.Author.Authenticated (Principal.Human alice) in
  List.iter
    (fun t ->
      match R.make ~head:R.genesis ~at_ms:1000 ~author ~kind:R.Kind.Slack_link ~body:(to_body_exn t) with
      | Error (R.Author_not_admitted _) -> Alcotest.fail "a principal may write a Slack link record"
      | Ok record ->
        (match R.of_line ~head:R.genesis (R.to_line record) with
         | Error error -> Alcotest.failf "the line is not read back: %s" (R.decode_error_to_string error)
         | Ok read ->
           Alcotest.(check string) "the kind" "slack_link" (R.Kind.to_string read.R.kind);
           (match E.of_body read.R.body with
            | Ok back -> Alcotest.(check bool) "the body" true (E.equal t back)
            | Error error -> Alcotest.failf "refused: %s" (E.error_to_string error))))
    [ linked (); unlinked ]
;;

(* A link belongs to the person who signed in with Slack; no system author and
   not the local operator writes one. *)
let no_other_author_may_write_one () =
  List.iter
    (fun (name, author) ->
      match R.make ~head:R.genesis ~at_ms:1000 ~author ~kind:R.Kind.Slack_link ~body:(to_body_exn unlinked) with
      | Error (R.Author_not_admitted _) -> ()
      | Ok _ -> Alcotest.failf "%s wrote a Slack link record" name)
    [ "the local operator", Authz_records.Author.Local_operator
    ; "system cron", Authz_records.Author.System_cron
    ; "system maintenance", Authz_records.Author.System_maintenance
    ]
;;

let () =
  Alcotest.run
    "authz_slack_link_event"
    [ "slack ids", [ Alcotest.test_case "alphabet and length" `Quick slack_ids ]
    ; ( "body"
      , [ Alcotest.test_case "bytes" `Quick bytes_of_the_body
        ; Alcotest.test_case "reads back" `Quick a_body_reads_back
        ; Alcotest.test_case "equality" `Quick equality_looks_at_every_member
        ; Alcotest.test_case "refused" `Quick a_body_that_is_not_a_slack_link_record_is_refused
        ] )
    ; ( "record"
      , [ Alcotest.test_case "carries the body" `Quick a_record_carries_the_body
        ; Alcotest.test_case "other authors" `Quick no_other_author_may_write_one
        ] )
    ]
;;
