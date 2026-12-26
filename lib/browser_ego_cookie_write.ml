open Result.Syntax

module Action = Browser_lane.Action

(* Cookie writes go through the Page's CDP session and change the
   operator's ego profile: the operator's own tabs and every task space on
   that profile see them, and they stay after the ego SDK process ends. The
   cookie is host-only for the tab's top document: setCookie takes the
   page's address, never a domain. Both steps read the cookies the
   page sees with getCookies before and after, so the answer is what the
   browser holds and never a value.

   A delete names each cookie by its name, domain and path as getCookies
   listed it: deleteCookies with a url and no path also deletes cookies of
   another path that the page does not see, and one with a name alone is
   refused. A CDP call that threw may or may not have taken effect, unless a
   read afterwards shows nothing changed. *)
let script = Browser_script_source.ego_cookie_write

let set_args ~label ~tab ({name; value; path; secure; http_only; same_site; max_age_sec} : Action.cookie) =
  `Assoc ["kind",`String "set";"label",`String label;"tabId",`Int tab;"name",`String name;"value",`String value;"path",`String path;
          "secure",`Bool secure;"httpOnly",`Bool http_only;
          "sameSite",Json_encode.option (fun site -> `String (Action.same_site_to_wire site)) same_site;
          "maxAgeSec",Json_encode.option (fun age -> `Int age) max_age_sec]

let delete_args ~label ~tab ~name = `Assoc ["kind",`String "delete";"label",`String label;"tabId",`Int tab;"name",`String name]

let profile_note = "the operator's own tabs and every task space on the ego profile see this change, \
  and it stays after the ego SDK process ends"

let set_note = "the cookie is in the operator's ego profile: " ^ profile_note
  ^ "; read_storage (BrowserRead mode=cookies) lists it and delete_cookie removes it"

let delete_note = "the cookies are gone from the operator's ego profile: " ^ profile_note

let unknown_set ~tab ~name = Printf.sprintf "set_cookie may have written cookie %s for tab %d's host: \
  read_storage (BrowserRead mode=cookies) lists it and delete_cookie removes it" name tab

let unknown_delete ~tab ~name = Printf.sprintf "delete_cookie may have deleted some of the cookies named %s that tab %d sees: \
  read_storage (BrowserRead mode=cookies) lists what is left" name tab

let shape what = Error ("ego answered " ^ what ^ " in another shape")
let set_cookie_shape = "a set cookie"
let deleted_shape = "a deleted cookie"
let same_site_shape = "a cookie's SameSite"

(* The browser's own cookie is read back for the name and path asked, on the
   page's host, so a domain cookie or one of another path is refused. *)
let set_receipt ~tab ~(cookie : Action.cookie) = function
  | `Assoc fields ->
    let optional = List.filter (fun key -> List.mem_assoc key fields) ["sameSite";"expiry"] in
    if not (String_assoc.keys_are (["name";"domain";"path";"secure";"httpOnly";"session";"replaced"] @ optional) fields)
    then shape set_cookie_shape
    else
      let get key = List.assoc key fields in
      let* same_site = match List.assoc_opt "sameSite" fields with
        | None -> Ok None
        | Some (`String wire) -> (match Action.same_site_of_wire wire with
            | Some site -> Ok (Some site) | None -> shape same_site_shape)
        | Some _ -> shape same_site_shape in
      (match get "name", get "domain", get "path", get "secure", get "httpOnly", get "session",
             List.assoc_opt "expiry" fields, get "replaced" with
       | `String name, `String domain, `String path, `Bool secure, `Bool http_only, `Bool session, expiry, `Bool replaced
         when name = cookie.name && path = cookie.path && domain <> "" && domain.[0] <> '.' ->
         let* lifetime = match session, expiry with
           | true, None -> Ok []
           | false, Some (`Int expiry) when expiry >= 0 -> Ok ["expiry",`Int expiry]
           | _ -> shape "a cookie's expiry" in
         Ok (`Assoc (["action",`String "set_cookie";"tabId",`Int tab;"name",`String name;"domain",`String domain;
                      "path",`String path;"secure",`Bool secure;"httpOnly",`Bool http_only]
                     @ Option.to_list (Option.map (fun site -> "sameSite",`String (Action.same_site_to_wire site)) same_site)
                     @ ["sessionCookie",`Bool session] @ lifetime
                     @ ["replaced",`Bool replaced;"valueWithheld",`Bool true;"lifetime",`String "ego_profile";
                        "refsInvalidated",`Bool true;"note",`String set_note]))
       | _ -> shape set_cookie_shape)
  | _ -> shape set_cookie_shape

let delete_receipt ~tab ~name = function
  | `Assoc ["deleted",`List rows] ->
    let* deleted = List.fold_right (fun row collected ->
        let* collected = collected in
        match row with
        | `Assoc fields when String_assoc.keys_are ["domain";"path"] fields ->
          (match List.assoc "domain" fields, List.assoc "path" fields with
           | `String domain, `String path when domain <> "" && path <> "" && path.[0] = '/' ->
             Ok (`Assoc ["domain",`String domain;"path",`String path] :: collected)
           | _ -> shape deleted_shape)
        | _ -> shape deleted_shape) rows (Ok []) in
    Ok (`Assoc ["action",`String "delete_cookie";"tabId",`Int tab;"name",`String name;"deleted",`List deleted;
                "refsInvalidated",`Bool true;"note",`String delete_note])
  | _ -> shape "a cookie delete"
