(* Uri.of_string may repair malformed authorities. Keep those bytes
   intact for the host's strict parser, including bracketed IPv6. *)
let parts =
  let char = {|(?:[A-Za-z0-9._~!$&'()*+,;=:@/\-]|%[a-fA-F0-9]{2})|} in
  let suffix = "(?:" ^ char ^ "|\\?)*" in
  Re.Perl.compile_pat
    ("\\A([A-Za-z][A-Za-z0-9.+\\-]*):(?://([^/?#]*))?("
     ^ char ^ "*)(?:\\?" ^ suffix ^ ")?(?:#" ^ suffix ^ ")?\\z")

let parse value =
  match Re.exec_opt parts value with
  | None -> None
  | Some groups ->
    let scheme = Re.Group.get groups 1 in
    let authority = Re.Group.get_opt groups 2 in
    let path = Re.Group.get groups 3 in
    let ambiguous = match authority with
      | Some _ -> path <> "" && path.[0] <> '/'
      | None -> String.starts_with ~prefix:"//" path in
    if ambiguous then None else
    match Http_origin.scheme_of_string scheme, authority with
    | Some _, Some host ->
      let raw = scheme ^ "://" ^ host in
      if Result.is_ok (Http_origin.parse raw) then Some (Some raw) else None
    | Some _, None -> None
    | None, (None | Some "") -> if path = "" then None else Some None
    | None, Some host ->
      if Option.is_some (Http_origin.parse_strict_host_port host) then Some None else None

let valid value = Option.is_some (parse value)
let server_origin value = Option.join (parse value)
