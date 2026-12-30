open Authz_types
open Test_server_login_http_fixture

module Http = Masc.Http_server_eio
module Q = Authz_browser_request
module R = Login_routes

(* What a page lets a person do about a GitHub login, read from the page as
   a browser parses it. *)
let login_of page = Account_page_reading.login ~start:"/auth/github/start" page

(* Where a login started from [page] comes back to: the value of each
   return_to field, read from the page as a browser parses it. *)
let return_to_of page =
  Markup_document.parse_html page
  |> Markup_document.elements_named "input"
  |> List.filter_map (fun input ->
    match Markup_document.attribute "name" input with
    | Some "return_to" -> Markup_document.attribute "value" input
    | Some _ | None -> None)
;;

let written_cookies reply = List.sort String.compare (List.map (fun line -> fst (cookie_of line)) (all "set-cookie" reply))

(* ---- the cases ---- *)

let a_browser_signs_in_acts_and_signs_out () =
  with_installation (fun t ->
    let admin = fresh_browser () in
    let started = start t admin [ "invite", admin_token; "return_to", "/keepers" ] in
    Alcotest.(check (list string)) "the start writes the transaction" [ Q.transaction_cookie ] (written_cookies started);
    Alcotest.(check bool) "to GitHub" true (String.starts_with ~prefix:Github_oauth.authorize_url (one "location" started));
    let url = one "location" started in
    Hashtbl.replace t.github.grants "github-code-0" (param url "code_challenge", 583231);
    let back =
      send
        admin
        t.router
        ~meth:"GET"
        ~path:("/auth/github/callback?" ^ Login_transport.form [ "state", param url "state"; "code", "github-code-0" ])
    in
    Alcotest.(check int) ("signed in: " ^ back.body) 200 back.status;
    Alcotest.(check (list string))
      "the callback writes two cookies"
      (List.sort String.compare [ Q.session_cookie; Q.transaction_cookie ])
      (written_cookies back);
    Alcotest.(check (list string)) "the browser keeps the session" [ Q.session_cookie ] (List.map fst admin.cookies);
    Alcotest.(check bool) "the page moves on to return_to" true (contains ~sub:"/keepers" back.body);
    Alcotest.(check string) "the length is the body's" (string_of_int (String.length back.body)) (one "content-length" back);
    let csrf = csrf_of t admin in
    let (_ : string) = registration_of (register t admin ~csrf {|{"provider":"github","user_id":7}|}) in
    let a_member = fresh_browser () in
    Alcotest.(check int) "the registered identity joins" 200 (sign_in t a_member ~user_id:7).status;
    let other = registration_of (register t admin ~csrf {|{"provider":"github","user_id":8}|}) in
    let removed =
      send admin t.router ~meth:"DELETE" ~path:("/api/v1/auth/allowlist/" ^ other) ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("removed: " ^ removed.body) 204 removed.status;
    Alcotest.(check int) "the removed identity does not join" 403 (sign_in t (fresh_browser ()) ~user_id:8).status;
    (* A list is a read as a browser sends one from this origin: no Origin
       header and no CSRF token. *)
    let listed path name =
      let reply = send admin t.router ~meth:"GET" ~path in
      Alcotest.(check int) (path ^ ": " ^ reply.body) 200 reply.status;
      match member name reply with
      | Some (`List items) -> List.length items
      | _ -> Alcotest.failf "%s: no %s in %S" path name reply.body
    in
    Alcotest.(check int) "the spent and the removed entry" 2 (listed "/api/v1/auth/allowlist" "registrations");
    Alcotest.(check int) "the first Admin's invitation" 1 (listed "/api/v1/auth/invites" "invites");
    Alcotest.(check int) "the Admin and the Member" 2 (listed "/api/v1/auth/members" "members");
    Alcotest.(check int) "no permission sets yet" 0 (listed "/api/v1/auth/permission-sets" "permission_sets");
    (* What one person may do, as an Admin reads it. The answer names the patches
       of the person, so a route of the workspace gives it. *)
    let person_router =
      Server_login_http.add_person_routes
        t.routes
        ~sw:t.sw
        ~env:t.env
        ~base_path:t.base
        ~observer_cursor:no_observer_position
        t.router
    in
    let member_id =
      let reply = send admin t.router ~meth:"GET" ~path:"/api/v1/auth/members" in
      let is_member item = Yojson.Safe.Util.member "role" item = `String "member" in
      match member "members" reply with
      | Some (`List items) ->
        (match List.find_opt is_member items with
         | Some item -> Yojson.Safe.Util.(to_string (member "user_id" item))
         | None -> Alcotest.failf "no Member in %S" reply.body)
      | _ -> Alcotest.failf "no members in %S" reply.body
    in
    let access ?(query = "") browser =
      send browser person_router ~meth:"GET" ~path:("/api/v1/auth/members/" ^ member_id ^ "/access" ^ query)
    in
    let read = access admin in
    Alcotest.(check int) ("access: " ^ read.body) 200 read.status;
    Alcotest.(check (option string))
      "the role"
      (Some "member")
      (Option.map Yojson.Safe.Util.to_string (member "role" read));
    Alcotest.(check (option bool)) "the Member acts" (Some true) (Option.map Yojson.Safe.Util.to_bool (member "acts" read));
    let held_permission name =
      match member "permissions" read with
      | Some (`List rows) ->
        (match List.find_opt (fun row -> Yojson.Safe.Util.member "name" row = `String name) rows with
         | Some row -> Yojson.Safe.Util.(to_bool (member "held" row))
         | None -> Alcotest.failf "no %s in %S" name read.body)
      | _ -> Alcotest.failf "no permissions in %S" read.body
    in
    Alcotest.(check bool) "a Member reads state" true (held_permission "CanReadState");
    Alcotest.(check bool) "a Member does not administer" false (held_permission "CanAdmin");
    let tools_of name =
      match member "permissions" read with
      | Some (`List rows) ->
        (match List.find_opt (fun row -> Yojson.Safe.Util.member "name" row = `String name) rows with
         | Some row -> Yojson.Safe.Util.(List.map to_string (to_list (member "tools" row)))
         | None -> Alcotest.failf "no %s in %S" name read.body)
      | _ -> Alcotest.failf "no permissions in %S" read.body
    in
    Alcotest.(check bool) "the status tool needs the read" true (List.mem "masc_status" (tools_of "CanReadState"));
    Alcotest.(check bool) "stopping a Keeper is not a read" false (List.mem "masc_keeper_down" (tools_of "CanReadState"));
    (match member "permissions" read with
     | Some (`List rows) ->
       Alcotest.(check int) "every permission is listed" (List.length Masc_domain.all_of_permission) (List.length rows)
     | _ -> Alcotest.failf "no permissions in %S" read.body);
    Alcotest.(check bool) "no tool asked, no tool answered" true (Option.is_none (member "tool" read));
    Alcotest.(check bool)
      "unattached Member has null permission_set"
      true
      (member "permission_set" read = Some `Null);
    let tool_answer name =
      let reply = access admin ~query:("?tool=" ^ name) in
      Alcotest.(check int) (name ^ ": " ^ reply.body) 200 reply.status;
      match member "tool" reply with
      | Some tool -> Yojson.Safe.Util.(to_string (member "answer" tool))
      | None -> Alcotest.failf "no tool in %S" reply.body
    in
    Alcotest.(check string) "a Member reads the status" "allowed" (tool_answer "masc_status");
    Alcotest.(check string) "a Member does not stop a Keeper" "outside_role" (tool_answer "masc_keeper_down");
    Alcotest.(check string) "a tool the catalog does not hold" "unregistered" (tool_answer "no_such_tool_for_access");
    Alcotest.(check int) "a Member reads no one's access" 403 (access a_member).status;
    Alcotest.(check int) "no session reads no access" 401 (access (fresh_browser ())).status;
    Alcotest.(check int)
      "an id no one has"
      404
      (send admin person_router ~meth:"GET" ~path:"/api/v1/auth/members/user-nobody/access").status;
    Alcotest.(check int)
      "a path past access"
      404
      (send admin person_router ~meth:"GET" ~path:("/api/v1/auth/members/" ^ member_id ^ "/access/more")).status;
    List.iter
      (fun path ->
        Alcotest.(check int) (path ^ " for a Member") 403 (send a_member t.router ~meth:"GET" ~path).status;
        Alcotest.(check int) (path ^ " with no session") 401 (send (fresh_browser ()) t.router ~meth:"GET" ~path).status;
        Alcotest.(check int)
          (path ^ " from another origin")
          403
          (send admin t.router ~meth:"GET" ~path ~headers:(changing ~origin:(Some "https://elsewhere.example") ())).status)
      [ "/api/v1/auth/allowlist"
      ; "/api/v1/auth/invites"
      ; "/api/v1/auth/members"
      ; "/api/v1/auth/changes"
      ; "/api/v1/auth/permission-sets"
      ];
    (* Permission-set CRUD and member attach/detach over HTTP. *)
    let created_ps =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:"/api/v1/auth/permission-sets"
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:{|{"name":"read only","permissions":["CanReadState"],"scope":{"runtimes":"all","allowed_effects":"all"}}|}
    in
    Alcotest.(check int) ("created ps: " ^ created_ps.body) 200 created_ps.status;
    let ps_id =
      match member "permission_set_id" created_ps with
      | Some (`String id) -> id
      | _ -> Alcotest.failf "no permission_set_id in %S" created_ps.body
    in
    Alcotest.(check int) "one permission set" 1 (listed "/api/v1/auth/permission-sets" "permission_sets");
    Alcotest.(check int)
      "revise permission set"
      204
      (send
         admin
         t.router
         ~meth:"PUT"
         ~path:("/api/v1/auth/permission-sets/" ^ ps_id)
         ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
         ~body:{|{"name":"read only v2","permissions":["CanReadState"],"scope":{"runtimes":"all","allowed_effects":"all"}}|})
        .status;
    Alcotest.(check int)
      "nested permission set PUT path is 404"
      404
      (send
         admin
         t.router
         ~meth:"PUT"
         ~path:("/api/v1/auth/permission-sets/" ^ ps_id ^ "/extra")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
         ~body:"{}")
        .status;
    Alcotest.(check int)
      "attach permission set to Member"
      204
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/permission-set")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
         ~body:(Printf.sprintf {|{"permission_set_id":%S}|} ps_id))
        .status;
    (* L3 view API reflects attached permission set and tool narrowing. *)
    let held_in reply name =
      match member "permissions" reply with
      | Some (`List rows) ->
        (match List.find_opt (fun row -> Yojson.Safe.Util.member "name" row = `String name) rows with
         | Some row -> Yojson.Safe.Util.(to_bool (member "held" row))
         | None -> Alcotest.failf "no %s in %S" name reply.body)
      | _ -> Alcotest.failf "no permissions in %S" reply.body
    in
    let narrowed_access = access admin ~query:"?tool=masc_add_task" in
    Alcotest.(check int) ("narrowed access: " ^ narrowed_access.body) 200 narrowed_access.status;
    Alcotest.(check bool) "narrowed Member keeps CanReadState" true (held_in narrowed_access "CanReadState");
    Alcotest.(check bool) "narrowed Member loses CanAddTask" false (held_in narrowed_access "CanAddTask");
    (match member "permission_set" narrowed_access with
     | Some ps_json ->
       Alcotest.(check string) "attached set id" ps_id Yojson.Safe.Util.(to_string (member "permission_set_id" ps_json));
       Alcotest.(check string) "attached set name" "read only v2" Yojson.Safe.Util.(to_string (member "name" ps_json));
       Alcotest.(check bool) "applied on Member" true Yojson.Safe.Util.(to_bool (member "applied" ps_json));
       let cut = Yojson.Safe.Util.(List.map to_string (to_list (member "narrowed_permissions" ps_json))) in
       Alcotest.(check bool) "CanAddTask listed as narrowed" true (List.mem "CanAddTask" cut);
       Alcotest.(check bool) "CanReadState not narrowed" false (List.mem "CanReadState" cut)
     | None -> Alcotest.failf "missing permission_set in %S" narrowed_access.body);
    (match member "tool" narrowed_access with
     | Some tool_json ->
       Alcotest.(check string)
         "tool answer is outside_permission_set"
         "outside_permission_set"
         Yojson.Safe.Util.(to_string (member "answer" tool_json));
       Alcotest.(check string)
         "tool permission is CanAddTask"
         "CanAddTask"
         Yojson.Safe.Util.(to_string (member "permission" tool_json));
       Alcotest.(check string)
         "tool names permission_set_name"
         "read only v2"
         Yojson.Safe.Util.(to_string (member "permission_set_name" tool_json))
     | None -> Alcotest.failf "missing tool in %S" narrowed_access.body);
    Alcotest.(check string) "narrowed Member still reads masc_status" "allowed" (tool_answer "masc_status");
    (* Promoting Member to Admin keeps set attached with applied=false; revoking restores narrowing. *)
    Alcotest.(check int)
      "grant-admin to narrowed Member"
      200
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/grant-admin")
         ~headers:(changing ~csrf ()))
        .status;
    let promoted_access = access admin ~query:"?tool=masc_add_task" in
    Alcotest.(check int) ("promoted access: " ^ promoted_access.body) 200 promoted_access.status;
    Alcotest.(check bool) "promoted Admin holds CanAddTask" true (held_in promoted_access "CanAddTask");
    Alcotest.(check bool) "promoted Admin holds CanAdmin" true (held_in promoted_access "CanAdmin");
    (match member "permission_set" promoted_access with
     | Some ps_json ->
       Alcotest.(check bool) "dormant on Admin" false Yojson.Safe.Util.(to_bool (member "applied" ps_json));
       Alcotest.(check (list string))
         "no narrowed permissions on Admin"
         []
         Yojson.Safe.Util.(List.map to_string (to_list (member "narrowed_permissions" ps_json)))
     | None -> Alcotest.failf "missing permission_set on promoted Admin in %S" promoted_access.body);
    Alcotest.(check string) "promoted Admin allowed masc_add_task" "allowed" (tool_answer "masc_add_task");
    Alcotest.(check int)
      "revoke-admin restores Member role"
      200
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/revoke-admin")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
         ~body:{|{"cause":"operational"}|})
        .status;
    let demoted_access = access admin ~query:"?tool=masc_add_task" in
    Alcotest.(check int) ("demoted access: " ^ demoted_access.body) 200 demoted_access.status;
    Alcotest.(check bool) "demoted Member loses CanAddTask again" false (held_in demoted_access "CanAddTask");
    (match member "permission_set" demoted_access with
     | Some ps_json ->
       Alcotest.(check bool) "re-applied after revoke-admin" true Yojson.Safe.Util.(to_bool (member "applied" ps_json))
     | None -> Alcotest.failf "missing permission_set on demoted Member in %S" demoted_access.body);
    Alcotest.(check string)
      "demoted Member refused masc_add_task again"
      "outside_permission_set"
      (tool_answer "masc_add_task");
    Alcotest.(check int)
      "held permission set refuses delete with 409"
      409
      (send admin t.router ~meth:"DELETE" ~path:("/api/v1/auth/permission-sets/" ^ ps_id) ~headers:(changing ~csrf ()))
        .status;
    Alcotest.(check int)
      "detach permission set from Member"
      204
      (send
         admin
         t.router
         ~meth:"DELETE"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/permission-set")
         ~headers:(changing ~csrf ()))
        .status;
    Alcotest.(check int)
      "delete unheld permission set"
      204
      (send admin t.router ~meth:"DELETE" ~path:("/api/v1/auth/permission-sets/" ^ ps_id) ~headers:(changing ~csrf ()))
        .status;
    Alcotest.(check int) "permission sets empty again" 0 (listed "/api/v1/auth/permission-sets" "permission_sets");
    Alcotest.(check int)
      "a path that only starts like a list"
      404
      (send admin t.router ~meth:"GET" ~path:"/api/v1/auth/membersX").status;
    let old = { cookies = admin.cookies } in
    let out = send admin t.router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~csrf ()) in
    Alcotest.(check int) ("signed out: " ^ out.body) 204 out.status;
    Alcotest.(check (list string)) "the cookie is cleared" [] (List.map fst admin.cookies);
    Alcotest.(check int)
      "the old cookie does not act"
      401
      (send old t.router ~meth:"GET" ~path:"/auth/session").status)
;;

(* Everybody who signed in reads what they hold, and an Admin reads the same of
   them. Their patches are files of the workspace. A file that the rack refuses
   does not say whose it is, so while there is one the answer does not claim to
   know the patches of anybody. *)
let a_person_reads_what_they_hold () =
  with_installation (fun t ->
    let router =
      Server_login_http.add_person_routes
        t.routes
        ~sw:t.sw
        ~env:t.env
        ~base_path:t.base
        ~observer_cursor:no_observer_position
        t.router
    in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let (_ : string) =
      registration_of (register t admin ~csrf:(csrf_of t admin) {|{"provider":"github","user_id":7}|})
    in
    let a_member = fresh_browser () in
    Alcotest.(check int) "a Member joins" 200 (sign_in t a_member ~user_id:7).status;
    let user_id = user_of t a_member in
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base in
    Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
    let write_patch id text = Fs_compat.save_file (Patchbay_toml.patch_file_path ~config_root ~id) text in
    let owned_by person = Printf.sprintf "[patch]\nname = \"A patch\"\nowner = \"%s\"\n" (User_id.to_string person) in
    write_patch "of-the-member" (owned_by user_id);
    write_patch "of-the-admin" (owned_by (user_of t admin));
    write_patch "of-nobody" "[patch]\nname = \"A patch\"\n";
    let own = Login_member_routes.own_access_path in
    let read browser path name =
      let reply = send browser router ~meth:"GET" ~path in
      Alcotest.(check int) (path ^ ": " ^ reply.body) 200 reply.status;
      Option.map Yojson.Safe.to_string (member name reply)
    in
    let check label expected shown = Alcotest.(check (option string)) label (Some expected) shown in
    check "their own" {|["of-the-member"]|} (read a_member own "patches");
    check
      "as an Admin reads it"
      {|["of-the-member"]|}
      (read admin (Printf.sprintf "/api/v1/auth/members/%s/access" (User_id.to_string user_id)) "patches");
    check
      "the tool they ask about"
      {|{"name":"masc_keeper_msg","answer":"allowed","permission":"CanBroadcast","keeper":"own_keeper"}|}
      (read a_member (own ^ "?tool=masc_keeper_msg") "tool");
    check_owner_bound_read ~router ~browser:a_member ~user_id ~path:own ~rows_field:"patches";
    write_patch "broken" "[patch\n";
    check "while a file is refused" "null" (read a_member own "patches"))
;;

(* The provider that a who-am-I answer names for the person, if it names one. *)
let whoami_provider router browser ?(headers = []) () =
  let reply = send browser router ~meth:"GET" ~path:"/api/v1/auth/whoami" ~headers in
  match member "identity_provider" reply with
  | Some (`String provider) -> Some provider
  | None -> None
  | Some _ -> Alcotest.failf "identity_provider is not a string in %S" reply.body
;;

(* The order states a window of its own past the cap, so its step is served. *)
let capped_toml =
  {|[runtime]
default = "main"
max-context = 64000

[runtime.orders.main]
max-context = 200000
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"
|}
;;

(* The receipt of [login_id] made readable by others, which the server
   refuses to read (test_runtime_setup_login_receipt.ml finds it the same
   way). *)
let spoil_receipt login_id =
  match Env_config_core.default_base_path_record_path_opt () with
  | None -> Alcotest.fail "no private registry root"
  | Some record ->
    Unix.chmod
      (Filename.concat (Filename.dirname record) ("credentials/setup-logins/" ^ login_id ^ ".json"))
      0o644
;;

let check_competing_models zone user_id ~name ~first ~second =
  let position () = Authz_record.next_seq (Authz_zone.snapshot zone).Authz_zone.head in
  let before = position () in
  let connect runtime =
    let body =
      Printf.sprintf
        {|{"keeper_id":"%s","runtime_id":"%s","if_unassigned":true}|}
        name runtime
    in
    let started = position () in
    let reply = Masc.Auth_preview_keeper.assign zone user_id ~body in
    let decision =
      match Yojson.Safe.from_string reply.R.body with
      | `Assoc fields ->
        (match List.assoc_opt "record" fields, List.assoc_opt "code" fields with
         | Some (`String label), None | None, Some (`String label) -> label
         | _ -> Alcotest.fail reply.R.body)
      | _ -> Alcotest.fail reply.R.body
    in
    started, (R.status_code reply.R.status, decision)
  in
  let starts, replies =
    Eio.Fiber.List.map ~max_fibers:2 connect [ first; second ] |> List.split
  in
  Alcotest.(check (list int)) "both calls began before the first append" [ before; before ] starts;
  let other =
    if String.equal first second then 200, "existing" else 409, "runtime_already_assigned"
  in
  Alcotest.(check (list (pair int string))) "one writer wins, in either order"
    [ (200, "assigned"); other ] (List.sort Stdlib.compare replies);
  Alcotest.(check int) "the two attempts appended one record" (before + 1) (position ())
;;

let the_preview_follows_a_login () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    let home = send admin router ~meth:"GET" ~path:"/" in
    Alcotest.(check int) "the home page" 200 home.status;
    Alcotest.(check bool)
      "a form may go to GitHub"
      true
      (contains ~sub:"form-action 'self' https://github.com" (one "content-security-policy" home));
    (* The policy lets a browser apply one sheet, the one the page wrote under
       the nonce of that policy. Under another nonce the browser applies no
       style at all. *)
    (match split_once ~on:"style-src 'nonce-" (one "content-security-policy" home) with
     | None -> Alcotest.fail "the policy of the home page names no style sheet"
     | Some (_, rest) ->
       let nonce =
         match split_once ~on:"'" rest with
         | Some (nonce, _) -> nonce
         | None -> Alcotest.fail "the style source of the policy does not end"
       in
       Alcotest.(check bool)
         "the sheet of the page is under the nonce of its policy"
         true
         (contains ~sub:(Printf.sprintf {|<style nonce="%s">|} nonce) home.body));
    (* A browser sends "Origin: null" with a form POST from a no-referrer page. *)
    Alcotest.(check string) "the form posts with its origin" "same-origin" (one "referrer-policy" home);
    let invitation = send admin router ~meth:"GET" ~path:"/accounts/invite" in
    Alcotest.(check int) "the invitation page" 200 invitation.status;
    List.iter
      (fun (path, answer) ->
        Alcotest.(check (list string))
          (path ^ " preserves nonce-protected HTML end to end")
          [ "no-store, no-transform" ] (all "cache-control" answer))
      [ "/", home; "/accounts/invite", invitation ];
    (* On each page a person can press the one submit button of the form that
       posts to the start route. *)
    Alcotest.check
      Account_page_reading.outcome
      "the home page starts a GitHub login"
      (Ok Account_page_reading.Open)
      (login_of home.body);
    Alcotest.check
      Account_page_reading.outcome
      "the invitation page starts one"
      (Ok Account_page_reading.Open)
      (login_of invitation.body);
    (* A login started from either page comes back to the console, and the
       script of the home page sends a signed-in browser to the same place:
       the address the form returns to (test_auth_preview_session.js). *)
    Alcotest.(check (list string))
      "a login from the home page comes back to the console"
      [ Account_page.console_path ]
      (return_to_of home.body);
    Alcotest.(check (list string))
      "a login from the invitation page comes back to the console"
      [ Account_page.console_path ]
      (return_to_of invitation.body);
    (* The sign-out the home page offers when the console cannot be opened
       sends the token in the header the logout route reads. *)
    Alcotest.(check bool)
      "the sign-out of the home page sends the CSRF header"
      true
      (contains
         ~sub:(Printf.sprintf {|headers: { "%s": token }|} Authz_browser_request.csrf_header)
         home.body);
    (* A server with no GitHub login client serves the same pages, and the
       button of the login cannot be pressed. *)
    (let no_github =
       Server_login_http.add_person_routes
         { t.routes with Login_routes.github = None }
         ~sw:t.sw
         ~env:t.env
         ~base_path:t.base
         ~observer_cursor:no_observer_position
         (Http.Router.create ())
     in
     List.iter
       (fun path ->
         let page = send (fresh_browser ()) no_github ~meth:"GET" ~path in
         Alcotest.(check int) ("with no GitHub client, " ^ path) 200 page.status;
         (* The same button, disabled, and the page says why: the button
            names its description, which is on the page and holds text. *)
         Alcotest.check
           Account_page_reading.outcome
           ("the login is closed and the page says why on " ^ path)
           (Ok Account_page_reading.Closed)
           (login_of page.body))
       [ "/"; "/accounts/invite" ]);
    (* On the computer of the server, with no GitHub or Google login, the home
       page sends the person to masc dashboard and has no login form to press. *)
    (let local =
       Masc.Auth_preview.home_page
         ~local_operator:true
         ~google:false
         ~nonce:(Csp_nonce.draw ())
         ~github:false
         ()
     in
     Alcotest.check
       Account_page_reading.outcome
       "no GitHub form beside the local operator's path"
       (Error Account_page_reading.No_form)
       (login_of local.Login_routes.body);
     Alcotest.(check bool)
       "the home page names the command"
       true
       (contains ~sub:"<code>masc dashboard</code>" local.Login_routes.body));
    (* The page of a sign-in link is served to anyone; a link is issued only
       to a request from this computer, which this one is not. *)
    Alcotest.(check int)
      "the page of a sign-in link"
      200
      (send (fresh_browser ()) router ~meth:"GET" ~path:Login_routes.local_link_page_path).status;
    (* The link names its dashboard page in the query. No query is the home
       page. A value no page has, or two values, get the 400 page:
       no sign-in script, so a link cannot send a signed-in browser to an
       address it names. *)
    List.iter
      (fun (query, page) ->
         let answer =
           send (fresh_browser ()) router ~meth:"GET"
             ~path:(Login_routes.local_link_page_path ^ query)
         in
         Alcotest.(check int) ("the page of a link with " ^ query) 200 answer.status;
         Alcotest.(check bool)
           (Printf.sprintf "a link with %s goes on to %s" query (Dashboard_page.name page))
           true
           (contains
              ~sub:
                (Printf.sprintf
                   "location.replace(%s)"
                   (Yojson.Safe.to_string (`String (Dashboard_page.path page))))
              answer.body))
      [ "", Dashboard_page.Home
      ; "?page=home", Dashboard_page.Home
      ; "?page=patchbay", Dashboard_page.Patchbay
      ];
    List.iter
      (fun query ->
         let answer =
           send (fresh_browser ()) router ~meth:"GET"
             ~path:(Login_routes.local_link_page_path ^ query)
         in
         Alcotest.(check int) ("no page for " ^ query) 400 answer.status;
         Alcotest.(check bool)
           ("no sign-in from " ^ query)
           false
           (contains ~sub:Login_routes.local_login_path answer.body))
      [ "?page=elsewhere"
      ; "?page=https%3A%2F%2Fexample.com"
      ; "?page=home&page=patchbay"
      ; "?page="
      ];
    Alcotest.(check string)
      "the link of masc dashboard --page patchbay"
      "/auth/local?page=patchbay#c"
      (Dashboard_page.link_path Dashboard_page.Patchbay ~code:"c");
    Alcotest.(check int)
      "no sign-in link for a peer off this computer"
      403
      (send
         ~headers:[ "Content-Type", "application/json" ]
         ~body:{|{"key":"x"}|}
         (fresh_browser ())
         router
         ~meth:"POST"
         ~path:Login_routes.local_login_links_path)
        .status;
    (* From this computer the route reads the body: a key this installation
       does not hold is the 404 of an absent key, where an unread body would
       be the 400 of a body that is not {"key"}. And / offers masc dashboard
       only where the local operator can sign in, which needs that key. *)
    (let from_this_computer ~meth ~path ~headers ~body =
       let output, drain =
         open_exchange ~peer_is_loopback:true ~authority router ~meth ~path ~headers ~body
       in
       ignore (drain () : bool);
       parse (Buffer.contents output)
     in
     Alcotest.(check int)
       "a link asked from this computer without a key"
       404
       (from_this_computer
          ~meth:"POST"
          ~path:Login_routes.local_login_links_path
          ~headers:[ "Content-Type", "application/json" ]
          ~body:{|{"key":"x"}|})
         .status;
     let home_here = from_this_computer ~meth:"GET" ~path:"/" ~headers:[] ~body:"" in
     Alcotest.(check bool)
       "no masc dashboard without a key"
       false
       (contains ~sub:"masc dashboard" home_here.body);
     Alcotest.check
       Account_page_reading.outcome
       "the GitHub login stays"
       (Ok Account_page_reading.Open)
       (login_of home_here.body));
    Alcotest.(check string)
      "nobody yet"
      ("401 " ^ Masc.Auth_gate.reason_to_string Masc.Auth_gate.Credential_required)
      (whoami router admin ());
    let back = sign_in t admin ~user_id:583231 ~fields:[ "invite", admin_token; "return_to", "/" ] in
    Alcotest.(check int) ("signed in: " ^ back.body) 200 back.status;
    Alcotest.(check string) "the Admin" "200 admin human by session" (whoami router admin ());
    Alcotest.(check (option string))
      "the Admin joined with GitHub"
      (Some "github")
      (whoami_provider router admin ());
    let user_id = user_of t admin in
    let accounts () = provider_accounts_of t user_id in
    Alcotest.(check (pair int string))
      "owns no subscription yet"
      (200, {|{"provider_accounts":[],"runtimes":[]}|})
      (accounts ());
    (* Plan D1: what the subscription routes write once a login and a call
       of the account pass, the list shows. *)
    let account = get_ok (Provider_account_id.of_string "account-1") in
    (match
       Authz_provider_account.link
         t.routes.R.zone
         ~user_id
         ~provider_account_id:account
         ~integration_id:(get_ok (Integration_id.of_string "claude_code"))
     with
     | Ok () -> ()
     | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
    let runtime_id = get_ok (Runtime_id.of_string "account-1.claude-sonnet-5-5") in
    (match
       Authz_runtime.make
         t.routes.R.zone
         ~user_id
         ~provider_account_id:account
         ~runtime_id
         ~asked:(asks_for "claude-sonnet-5-5")
         ~self_effects:Effect.(Set.of_list [ Invoke_model; Use_tool ])
         ~draw:(fun () -> "grant-1")
     with
     | Ok grant -> Alcotest.(check string) "the Self grant" "grant-1" (Grant_id.to_string grant)
     | Error error -> Alcotest.fail (Authz_write.error_detail error));
    (* Plan L2b: three accounts whose logins left receipts, named so the log
       keeps them in this order. The login of the first was of Codex, which
       the workspace declared then and will not declare here. The receipt of
       the second is made unreadable on disk; the list still reads its
       integration from the log record. The third is Claude Code. *)
    let codex = String.make 64 'c' in
    let spoiled = String.make 64 'd' in
    let connected = String.make 64 'e' in
    connect t ~user_id ~login_id:codex ~integration:"codex" [ "gpt-5.5" ];
    connect t ~user_id ~login_id:spoiled ~integration:"claude_code" [ "claude-sonnet-5" ];
    spoil_receipt spoiled;
    connect t ~user_id ~login_id:connected ~integration:"claude_code" [ "claude-sonnet-5"; "claude-opus-9"; "agy-only" ];
    let account id fact = Printf.sprintf {|{"provider_account_id":"%s","kind":"login",%s}|} id fact in
    let runtime account model unread =
      Printf.sprintf
        {|{"runtime_id":"%s.%s","provider_account_id":"%s","model":"%s","effort":null,"thinking":null,"unread":%s}|}
        account model account model unread
    in
    let callable = "null" in
    let unread code = Printf.sprintf "%S" code in
    let answer ~account_1_model ~codex_model ~spoiled_model connected_models =
      Printf.sprintf
        {|{"provider_accounts":[%s],"runtimes":[%s]}|}
        (String.concat
           ","
           [ account "account-1" {|"integration_id":"claude_code"|}
           ; account codex {|"integration_id":"codex"|}
           ; account spoiled {|"integration_id":"claude_code"|}
           ; account connected {|"integration_id":"claude_code"|}
           ])
        (String.concat
           ","
           (runtime "account-1" "claude-sonnet-5-5" account_1_model
            :: runtime codex "gpt-5.5" codex_model
            :: runtime spoiled "claude-sonnet-5" spoiled_model
            :: List.map (fun (model, unread) -> runtime connected model unread) connected_models))
    in
    (* This workspace has no runtime.toml yet. *)
    Alcotest.(check (pair int string))
      "owns the subscriptions and their Runtimes"
      ( 200
      , answer
          ~account_1_model:(unread "configuration_unavailable")
          ~codex_model:(unread "configuration_unavailable")
          ~spoiled_model:(unread "configuration_unavailable")
          (List.map
             (fun model -> model, unread "configuration_unavailable")
             [ "agy-only"; "claude-opus-9"; "claude-sonnet-5" ]) )
      (accounts ());
    (* Plan D1-5: the person makes a Keeper and gives it their Runtime. *)
    let csrf = csrf_of t admin in
    let keeper_post ?(csrf = Some csrf) path body =
      let reply =
        send
          admin
          router
          ~meth:"POST"
          ~path
          ~headers:(changing ?csrf () @ [ "Content-Type", "application/json" ])
          ~body
      in
      reply.status, reply.body
    in
    let keepers () =
      let reply = send admin router ~meth:"GET" ~path:Masc.Auth_preview_keeper.keepers_path in
      reply.status, reply.body
    in
    let made = Masc.Auth_preview_keeper.keepers_path in
    let assign = Masc.Auth_preview_keeper.assign_path in
    let check_reply label expected actual = Alcotest.(check (pair int string)) label expected actual in
    check_reply "owns no Keeper yet" (200, {|{"keepers":[]}|}) (keepers ());
    Alcotest.(check int)
      "a Keeper without the CSRF token stops at the gate"
      403
      (fst (keeper_post ~csrf:None made {|{"keeper_id":"keeper-1"}|}));
    check_reply
      "a name that is not a Keeper name"
      ( 400
      , {|{"error":"keeper_name must match [A-Za-z0-9._-]+ and must not be a reserved path component (. or ..)"}|}
      )
      (keeper_post made {|{"keeper_id":".."}|});
    check_reply
      "a Keeper"
      (200, {|{"keeper_id":"keeper-1","record":"made","definition":"written"}|})
      (keeper_post made {|{"keeper_id":"keeper-1"}|});
    check_reply
      "the same Keeper again"
      (200, {|{"keeper_id":"keeper-1","record":"existing","definition":"existing"}|})
      (keeper_post made {|{"keeper_id":"keeper-1"}|});
    check_reply
      "the same Keeper with a mode it does not have"
      ( 409
      , {|{"error":"You made this Keeper before, and its instructions or its activation mode differ. Nothing was changed. Use another name for a Keeper with these."}|} )
      (keeper_post made {|{"keeper_id":"keeper-1","activation_mode":"autonomous"}|});
    check_reply
      "and with the one it has"
      (200, {|{"keeper_id":"keeper-1","record":"existing","definition":"existing"}|})
      (keeper_post made {|{"activation_mode":"on_demand","keeper_id":"keeper-1"}|});
    (* Python writes Korean text as [\uXXXX], twice its bytes. The length that
       counts is the text's, so the body is read whole and then judged. *)
    check_reply
      "long instructions a client escaped"
      (400, {|{"error":"The instructions are longer than 12288 bytes."}|})
      (keeper_post
         made
         (Printf.sprintf
            {|{"keeper_id":"keeper-long","instructions":"%s"}|}
            (String.concat "" (List.init 12289 (fun _ -> {|\u0061|})))));
    check_reply
      "a Runtime no one made"
      (404, {|{"error":"No model of yours has this id."}|})
      (keeper_post assign {|{"keeper_id":"keeper-1","runtime_id":"account-2.claude-sonnet-5-5"}|});
    check_reply
      "its owner's Runtime"
      ( 200
      , {|{"keeper_id":"keeper-1","runtime_id":"account-1.claude-sonnet-5-5","record":"assigned"}|} )
      (keeper_post assign {|{"keeper_id":"keeper-1","runtime_id":"account-1.claude-sonnet-5-5"}|});
    check_reply
      "the Keeper on its Runtime"
      (200, listed_keepers t user_id [ "keeper-1", Some "account-1.claude-sonnet-5-5" ])
      (keepers ());
    check_owner_bound_read ~router ~browser:admin ~user_id ~path:made ~rows_field:"keepers";
    (* Plan D2-8: a turn is judged as [Manage_own_keeper] with the person's
       namespace. A turn of a Keeper no one made gets past the gate and stops
       at the records, before any client starts. *)
    let turn = Masc.Auth_preview_keeper.turn_path in
    Alcotest.(check int)
      "a turn without the CSRF token stops at the gate"
      403
      (fst (keeper_post ~csrf:None turn {|{"keeper_id":"keeper-1","message":"hello"}|}));
    check_reply
      "a turn of a Keeper no one made"
      (404, {|{"error":"No Keeper of yours has this name.","code":"unknown_keeper"}|})
      (keeper_post turn {|{"keeper_id":"keeper-2","message":"hello"}|});
    (* A creation form can send both choices in one request. Ask for the
       opposite mode, then the original one, to check what was persisted.
       This Keeper has no model assigned. *)
    let autonomous =
      {|{"keeper_id":"heron","activation_mode":"autonomous","instructions":"  일지를 정리합니다.\n  날짜부터 씁니다."}|}
    in
    Alcotest.(check int) "create with both a role and autonomous turns"
      200 (fst (keeper_post made autonomous));
    Alcotest.(check int) "an explicit on-demand choice conflicts with autonomous"
      409 (fst (keeper_post made {|{"keeper_id":"heron","activation_mode":"on_demand"}|}));
    Alcotest.(check int) "the same mode with a different role conflicts"
      409 (fst (keeper_post made {|{"keeper_id":"heron","activation_mode":"autonomous","instructions":"새 역할"}|}));
    check_reply "neither refusal changes the saved choices"
      (200, {|{"keeper_id":"heron","record":"existing","definition":"existing"}|})
      (keeper_post made autonomous);
    (* Two windows can finish creation and connect a model in either order.
       A delayed first choice may not replace the one that arrived first. *)
    let initial = "account-1.claude-sonnet-5-5" in
    let other = connected ^ ".claude-opus-9" in
    let connect_first runtime =
      keeper_post assign
        (Printf.sprintf {|{"keeper_id":"heron","runtime_id":"%s","if_unassigned":true}|} runtime)
    in
    let assigned runtime record =
      200, Printf.sprintf {|{"keeper_id":"heron","runtime_id":"%s","record":"%s"}|} runtime record
    in
    let head () =
      Authz_record.head_hash (Authz_zone.snapshot t.routes.R.zone).Authz_zone.head
      |> Authz_record.Hash.to_hex
    in
    Alcotest.(check int) "a first model still has to belong to the caller" 404
      (fst (connect_first "account-2.claude-sonnet-5-5"));
    check_reply "connect the first model" (assigned initial "assigned") (connect_first initial);
    let first_head = head () in
    check_reply "retrying the same first choice is idempotent"
      (assigned initial "existing") (connect_first initial);
    let conflict =
      409, {|{"error":"Another model is already connected. Nothing was changed.","code":"runtime_already_assigned"}|}
    in
    check_reply "a late first choice cannot replace another model" conflict (connect_first other);
    Alcotest.(check int) "a malformed condition cannot turn into an explicit switch" 400
      (fst (keeper_post assign
              (Printf.sprintf {|{"keeper_id":"heron","runtime_id":"%s","if_unassigned":false}|} other)));
    Alcotest.(check string) "no duplicate or refused assignment was recorded" first_head (head ());
    check_reply "the owner can still switch models explicitly"
      (assigned other "assigned")
      (keeper_post assign (Printf.sprintf {|{"keeper_id":"heron","runtime_id":"%s"}|} other));
    check_reply "even the original first choice cannot undo that switch" conflict (connect_first initial);
    check_reply "the list still has the model selected in settings"
      (200, listed_keepers t user_id [ "heron", Some other; "keeper-1", Some initial ])
      (keepers ());
    List.iter
      (fun (name, second) ->
        Alcotest.(check int) "a Keeper with no model" 200
          (fst (keeper_post made (Printf.sprintf {|{"keeper_id":"%s"}|} name)));
        check_competing_models t.routes.R.zone user_id ~name ~first:initial ~second)
      [ "same-model", initial; "different-models", other ];
    Alcotest.(check int)
      "a connect without the CSRF token stops at the gate"
      403
      (send
         admin
         router
         ~meth:"POST"
         ~path:Masc.Auth_preview.connect_path
         ~headers:[ "Origin", same_origin; "Content-Type", "application/json" ]
         ~body:{|{"integration_id":"claude_code"}|})
        .status;
    Alcotest.(check string)
      "a session and a bearer"
      ("401 " ^ Masc.Auth_gate.reason_to_string Masc.Auth_gate.Several_credentials)
      (whoami router admin ~headers:[ "Authorization", "Bearer " ^ String.make 64 'f' ] ());
    (* Plan L2a: the integrations are read from the runtime.toml. This
       workspace has none, so the read says it cannot read one. *)
    let integrations () =
      Masc.Person_integrations_view.load ~base_path:t.base
      |> Result.map
           (List.map (fun (row : Masc.Person_integrations_view.integration) -> row.integration_id))
    in
    Alcotest.(check (result (list string) string))
      "the integrations of a workspace with no runtime.toml"
      (Error "The workspace configuration could not be read.")
      (integrations ());
    (* Once the workspace declares its providers, the read gives them: the
       Claude Code one, and not the Antigravity one, which the connect route
       refuses a person by the same rule. *)
    declare_providers t;
    Alcotest.(check (result (list string) string))
      "the provider the person may connect"
      (Ok [ "claude_code" ])
      (integrations ());
    let refused sentence = 400, Yojson.Safe.to_string (`Assoc [ "error", `String sentence ]) in
    check_reply
      "a connect of what a person may not connect"
      (refused
         "Antigravity ACP is not connected in multi-account mode: its credentials are stored in the shared \
          host OS keyring/CLI store, which has no per-user isolation.")
      (keeper_post Masc.Auth_preview.connect_path {|{"integration_id":"agy"}|});
    (* A client the server knows that the workspace does not declare: an
       account of it could not be used, so its login does not start. *)
    check_reply
      "a connect of a client the workspace does not declare"
      (refused "This workspace has no service of this id to sign in to.")
      (keeper_post Masc.Auth_preview.connect_path {|{"integration_id":"codex"}|});
    check_reply
      "a connect of a declared server over HTTP"
      (refused "This integration does not use this kind of account.")
      (keeper_post Masc.Auth_preview.connect_path {|{"integration_id":"local"}|});
    check_reply
      "a connect of a malformed integration id fails before starting login"
      (refused "In multi-account mode a login requires a valid integration id.")
      (keeper_post Masc.Auth_preview.connect_path {|{"integration_id":"Bad/Id"}|});
    (* With the runtime.toml, a Runtime has the model its record says, whether
       or not the workspace asks for that model itself. The workspace does not
       declare Codex, and nobody says how much agy-only and claude-opus-9 take
       on Claude Code. *)
    check_reply
      "the models of the Runtimes"
      ( 200
      , answer
          ~account_1_model:callable
          ~codex_model:(unread "template_not_declared")
          ~spoiled_model:callable
          [ "agy-only", unread "not_materialized"
          ; "claude-opus-9", unread "not_materialized"
          ; "claude-sonnet-5", callable
          ] )
      (accounts ());
    (* The operator caps every window under the least Claude Code takes. No turn
       runs on these Runtimes any more, and the list says so. *)
    declare_providers t ~toml:capped_toml;
    check_reply
      "the Runtimes under a cap their client does not take"
      ( 200
      , answer
          ~account_1_model:(unread "not_materialized")
          ~codex_model:(unread "template_not_declared")
          ~spoiled_model:(unread "not_materialized")
          (List.map
             (fun model -> model, unread "not_materialized")
             [ "agy-only"; "claude-opus-9"; "claude-sonnet-5" ]) )
      (accounts ());
    let out = send admin router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~csrf ()) in
    Alcotest.(check int) ("signed out: " ^ out.body) 204 out.status;
    Alcotest.(check string)
      "nobody again"
      ("401 " ^ Masc.Auth_gate.reason_to_string Masc.Auth_gate.Credential_required)
      (whoami router admin ());
    Alcotest.(check int)
      "and no Keepers"
      401
      (send admin router ~meth:"GET" ~path:Masc.Auth_preview_keeper.keepers_path).status)
;;

let what_the_server_reads () =
  with_installation (fun t ->
    let check label expected (reply : reply) =
      Alcotest.(check int) (label ^ ": " ^ reply.body) expected reply.status;
      Alcotest.(check (list string))
        (label ^ ": a 401 says what the server takes, and nothing else does")
        (if expected = 401 then [ "Bearer" ] else [])
        (all "www-authenticate" reply)
    in
    let b = fresh_browser () in
    check "a start from another origin" 403 (start t ~headers:[ "Origin", "https://evil.example" ] b []);
    check "a start with no origin" 403 (start t ~headers:[] b []);
    check "a start with two origins" 403 (start t ~headers:[ "Origin", same_origin; "Origin", same_origin ] b []);
    check "a field twice" 400 (start t b [ "return_to", "/"; "return_to", "/a" ]);
    check
      "a value with a bare comma"
      400
      (send b t.router ~meth:"POST" ~path:"/auth/github/start" ~headers:[ "Origin", same_origin ] ~body:"return_to=/a,b");
    check
      "empty sequences"
      303
      (send b t.router ~meth:"POST" ~path:"/auth/github/start" ~headers:[ "Origin", same_origin ] ~body:"&return_to=/&&");
    check
      "a field with no name"
      400
      (send b t.router ~meth:"POST" ~path:"/auth/github/start" ~headers:[ "Origin", same_origin ] ~body:"=");
    check
      "a body over the bound"
      413
      (send
         b
         t.router
         ~meth:"POST"
         ~path:"/auth/github/start"
         ~headers:[ "Origin", same_origin ]
         ~body:(String.make (Server_login_http.max_request_bytes + 1) 'a'));
    let back = send b t.router ~meth:"GET" ~path:"/auth/github/callback?state=s&code=c" in
    check "a callback with no transaction" 401 back;
    Alcotest.(check (list string)) "it clears the transaction cookie" [ Q.transaction_cookie ] (written_cookies back);
    let admin = fresh_browser () in
    check "the Admin joins" 200 (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231);
    let csrf = csrf_of t admin in
    check
      "a session read with a bearer"
      401
      (send admin t.router ~meth:"GET" ~path:"/auth/session" ~headers:[ "Authorization", "Bearer x" ]);
    (* A browser sends one session cookie, so these are written by hand. *)
    let one = Q.session_cookie ^ "=" ^ List.assoc Q.session_cookie admin.cookies in
    let in_one_field = [ "Cookie", one ^ "; " ^ one ] in
    let by_hand ~meth ~path headers = send (fresh_browser ()) t.router ~meth ~path ~headers in
    check "a session read with the cookie twice" 401 (by_hand ~meth:"GET" ~path:"/auth/session" in_one_field);
    check
      "a session read with the cookie in two fields"
      401
      (by_hand ~meth:"GET" ~path:"/auth/session" [ "Cookie", one; "Cookie", one ]);
    check
      "a sign-out with the cookie twice"
      401
      (by_hand ~meth:"POST" ~path:"/auth/logout" (in_one_field @ changing ~csrf ()));
    check
      "a start with the cookie twice"
      401
      (by_hand ~meth:"POST" ~path:"/auth/github/start" (in_one_field @ [ "Origin", same_origin ]));
    check "the session of the Admin still reads" 200 (send admin t.router ~meth:"GET" ~path:"/auth/session");
    check "a sign-out with no token" 403 (send admin t.router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ()));
    check
      "a sign-out with no origin"
      403
      (send admin t.router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~origin:None ~csrf ()));
    Alcotest.(check (list string)) "the refusals keep the cookie" [ Q.session_cookie ] (List.map fst admin.cookies);
    check "an identity that is not JSON" 400 (register t admin ~csrf "provider=github&user_id=9");
    check
      "a removal at the collection"
      405
      (send admin t.router ~meth:"DELETE" ~path:"/api/v1/auth/allowlist" ~headers:(changing ~csrf ()));
    check
      "a removal of an id the allowlist never had"
      404
      (send admin t.router ~meth:"DELETE" ~path:"/api/v1/auth/allowlist/registration-9" ~headers:(changing ~csrf ())))
;;

let the_route_table () =
  with_installation (fun t ->
    let routes = Http.Router.routes t.router in
    Alcotest.(check (list string))
      "the paths"
      [ "/api/v1/auth/allowlist"
      ; "/api/v1/auth/allowlist"
      ; "/api/v1/auth/allowlist/"
      ; "/api/v1/auth/changes"
      ; "/api/v1/auth/credentials"
      ; "/api/v1/auth/invites"
      ; "/api/v1/auth/invites"
      ; "/api/v1/auth/invites/"
      ; "/api/v1/auth/members"
      ; "/api/v1/auth/members/"
      ; "/api/v1/auth/members/"
      ; "/api/v1/auth/pats"
      ; "/api/v1/auth/pats"
      ; "/api/v1/auth/pats/"
      ; "/api/v1/auth/permission-sets"
      ; "/api/v1/auth/permission-sets"
      ; "/api/v1/auth/permission-sets/"
      ; "/api/v1/auth/permission-sets/"
      ; "/api/v1/auth/runtimes/"
      ; "/api/v1/auth/runtimes/"
      ; "/api/v1/auth/runtimes/"
      ; "/api/v1/auth/sessions"
      ; "/api/v1/auth/sessions/"
      ; "/api/v1/auth/sessions/end-others"
      ; "/auth/github/callback"
      ; "/auth/github/start"
      ; "/auth/logout"
      ; "/auth/oidc/callback"
      ; "/auth/oidc/start"
      ; "/auth/session"
      ]
      (List.sort String.compare (List.map (fun route -> route.Http.Router.path) routes));
    List.iter
      (fun route ->
        Alcotest.(check bool)
          (route.Http.Router.path ^ " authenticates through the browser session")
          true
          (route.Http.Router.access = Masc.Route_access.Self_authenticated Masc.Route_access.Browser_session))
      routes)
;;

let the_query_credential () =
  List.iter
    (fun (meth, target, expected) ->
      Alcotest.(check bool)
        target
        expected
        (Server_auth.request_carries_query_credential (Httpun.Request.create meth target)))
    [ `GET, "/events/presence?token=x", true
    ; `GET, "/events/presence?token=", true
    ; `GET, "/mcp?sse_kind=observer&token=x", true
    ; `GET, "/mcp?token=x", false
    ; `GET, "/api/v1/ide/lsp?token=x", true
    ; `POST, "/api/v1/ide/lsp?token=x", false
    ; `GET, "/auth/session?token=x", false
    ; `GET, "/events/presence", false
    ]
;;

let method_and_origin_classification () =
  let dev_origin = "http://127.0.0.1:5173" in
  let make_request ?(meth = `POST) ?(headers = []) () =
    Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) meth "/auth/session"
  in
  List.iter
    (fun (meth, expected) ->
      let request = make_request ~meth () in
      let label = Httpun.Method.to_string meth in
      Alcotest.(check bool)
        (label ^ " method_of")
        true
        (Server_auth_gate_wrappers.method_of request = expected);
      Alcotest.(check bool)
        (label ^ " gate_request agrees with method_of")
        true
        ((Server_auth_gate_wrappers.gate_request ~request_authority:authority request).Masc.Auth_gate.method_
         = expected))
    [ `GET, Q.Safe
    ; `HEAD, Q.Safe
    ; `POST, Q.Unsafe
    ; `PUT, Q.Unsafe
    ; `DELETE, Q.Unsafe
    ; `CONNECT, Q.Unsafe
    ; `OPTIONS, Q.Unsafe
    ; `TRACE, Q.Unsafe
    ; `Other "PATCH", Q.Unsafe
    ];
  let dev_config =
    match Server_auth_config.resolve { Server_auth_config.loopback_dev_mutation_origins = dev_origin } with
    | Ok config -> config
    | Error error -> Alcotest.fail (Server_auth_config.resolve_error_to_string error)
  in
  Server_auth.For_testing.restore_auth_config (Some dev_config);
  Fun.protect
    ~finally:(fun () -> Server_auth.For_testing.restore_auth_config None)
    (fun () ->
      let check_origin label headers expected_admission expected_origin =
        let request = make_request ~headers () in
        Alcotest.(check bool)
          (label ^ " classify_request_origin")
          true
          (Server_auth.classify_request_origin ~request_authority:authority request = expected_admission);
        Alcotest.(check bool)
          (label ^ " origin_of")
          true
          (Server_auth_gate_wrappers.origin_of ~request_authority:authority request = expected_origin);
        Alcotest.(check bool)
          (label ^ " gate_request agrees with origin_of")
          true
          ((Server_auth_gate_wrappers.gate_request ~request_authority:authority request).Masc.Auth_gate.origin
           = expected_origin)
      in
      check_origin
        "same origin"
        [ "Origin", same_origin ]
        (Server_auth.Single_origin { origin = same_origin; admission = Server_auth.Same_origin })
        Q.Same_origin;
      check_origin
        "allowlisted single-user dev origin is Other_origin in multi-account mode"
        [ "Origin", dev_origin ]
        (Server_auth.Single_origin { origin = dev_origin; admission = Server_auth.Allowed_dev_origin })
        Q.Other_origin;
      check_origin
        "rejected foreign origin"
        [ "Origin", "https://evil.example" ]
        (Server_auth.Single_origin { origin = "https://evil.example"; admission = Server_auth.Rejected })
        Q.Other_origin;
      check_origin
        "multiple origins"
        [ "Origin", same_origin; "Origin", same_origin ]
        Server_auth.Multiple_origins
        Q.Other_origin;
      check_origin
        "malformed origin"
        [ "Origin", "not-an-origin" ]
        Server_auth.Malformed_origin
        Q.Other_origin;
      check_origin
        "missing origin"
        []
        Server_auth.Missing_origin
        Q.No_origin;
      (* Confirm Server_login_http refuses an allowlisted single-user dev origin
         via the same shared Server_auth_gate_wrappers.origin_of classification. *)
      with_installation (fun t ->
        let reply = start t ~headers:[ "Origin", dev_origin ] (fresh_browser ()) [] in
        Alcotest.(check int)
          ("dev origin refused at /auth/github/start: " ^ reply.body)
          403
          reply.status))
;;

let public_base_url = Option.map (fun text -> Result.get_ok (Public_base_url.parse text))

let preview_return_to_and_http_diagnostic () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let browser = fresh_browser () in
    let dashboard_home = send browser router ~meth:"GET" ~path:"/?return_to=%2Fdashboard" in
    Alcotest.(check int) "GET /?return_to=/dashboard" 200 dashboard_home.status;
    Alcotest.(check (list string))
      "honors safe relative return_to=/dashboard"
      [ "/dashboard" ]
      (return_to_of dashboard_home.body);
    Alcotest.(check bool)
      "loopback HTTP authority surfaces explicit cookie transport note"
      true
      (contains ~sub:{|data-cookie-transport="loopback_http_cookies"|} dashboard_home.body);
    let dashboard_account =
      send browser router ~meth:"GET" ~path:"/?return_to=%2Fdashboard%23%2Faccount"
    in
    Alcotest.(check (list string))
      "maps /dashboard#/account to console path that passes Local_path and redirects to /dashboard#/account"
      [ Account_page.console_path ]
      (return_to_of dashboard_account.body);
    List.iter
      (fun bad ->
        let reply =
          send
            browser
            router
            ~meth:"GET"
            ~path:("/?return_to=" ^ Uri.pct_encode ~component:`Query_value bad)
        in
        Alcotest.(check (list string))
          ("rejects unsafe return_to " ^ bad)
          [ Account_page.console_path ]
          (return_to_of reply.body))
      [ "//evil.example"
      ; "https://evil.example/pwn"
      ; "/\\evil.example"
      ; "javascript:alert(1)"
      ; "dashboard"
      ; "/<script>"
      ];
    Alcotest.(check string)
      "resolve_return_to accepts safe relative path with query"
      "/dashboard/keepers?tab=active"
      (Masc.Auth_preview.resolve_return_to (Some "/dashboard/keepers?tab=active"));
    let projected_of ~bind_host ~explicit_base_url =
      match
        Server_request_authority.make_trust_policy
          ~bind_host
          ~bind_port:8935
          ~https_port:None
          ~explicit_base_url:(public_base_url explicit_base_url)
      with
      | Ok policy -> Server_request_authority.projection_context policy
      | Error error -> Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
    in
    let remote_http =
      exchange_with_authority
        ~authority:
          (projected_of ~bind_host:"127.0.0.1" ~explicit_base_url:(Some "http://masc.example"))
        router
        ~meth:"GET"
        ~path:"/"
        ~headers:[]
        ~body:""
    in
    Alcotest.(check bool)
      "loopback bind behind plain-HTTP public host renders non_https_cookies_dropped alert"
      true
      (contains ~sub:{|data-cookie-transport="non_https_cookies_dropped"|} remote_http.body
       && contains ~sub:{|role="alert"|} remote_http.body);
    let wildcard_local =
      exchange_with_authority
        ~authority:(projected_of ~bind_host:"0.0.0.0" ~explicit_base_url:None)
        router
        ~meth:"GET"
        ~path:"/"
        ~headers:[]
        ~body:""
    in
    Alcotest.(check bool)
      "wildcard bind serving loopback 127.0.0.1 renders loopback_http_cookies note"
      true
      (contains ~sub:{|data-cookie-transport="loopback_http_cookies"|} wildcard_local.body
       && contains ~sub:{|role="note"|} wildcard_local.body))
;;

let cookie_diagnostic_uses_browser_origin () =
  let check_origin label ~bind_host ~base_url expected =
    let policy =
      match
        Server_request_authority.make_trust_policy
          ~bind_host ~bind_port:8935 ~https_port:None
          ~explicit_base_url:(public_base_url base_url)
      with
      | Ok policy -> policy
      | Error error -> Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
    in
    let status =
      Server_request_authority.projection_context policy
      |> Server_login_http.cookie_transport_of_authority
      |> Authz_browser_request.cookie_transport_code
    in
    Alcotest.(check string) label expected status
  in
  check_origin "local browser can use an HTTP loopback origin on a wildcard bind"
    ~bind_host:"0.0.0.0" ~base_url:None "loopback_http_cookies";
  check_origin "remote HTTP origin remains remote behind a loopback bind"
    ~bind_host:"127.0.0.1" ~base_url:(Some "http://masc.example") "non_https_cookies_dropped";
  check_origin "public HTTPS origin can use Secure cookies behind a loopback bind"
    ~bind_host:"127.0.0.1" ~base_url:(Some "https://masc.example") "https_secure_cookies"
;;

let suites =
  [ ( "browser sign-in"
    , [ Alcotest.test_case "a browser signs in, acts and signs out" `Quick a_browser_signs_in_acts_and_signs_out
      ; Alcotest.test_case "a person reads what they hold" `Quick a_person_reads_what_they_hold
      ; Alcotest.test_case "the preview follows a login" `Quick the_preview_follows_a_login
      ; Alcotest.test_case
            "preview return_to validation and loopback HTTP diagnostic"
            `Quick
            preview_return_to_and_http_diagnostic
      ; Alcotest.test_case "cookie diagnostic uses the browser origin" `Quick
            cookie_diagnostic_uses_browser_origin
      ; Alcotest.test_case "what the server reads" `Quick what_the_server_reads
      ; Alcotest.test_case "the route table" `Quick the_route_table
      ; Alcotest.test_case "the query credential" `Quick the_query_credential
      ; Alcotest.test_case "method and origin classification" `Quick method_and_origin_classification
      ] )
  ]
