let read_memory = Masc_domain.CanReadState
let ask_observer = Masc_domain.CanAdmin

let for_browser ~acts ~role ~narrowing =
  let decision permission =
    if not acts then `String "not_acting"
    else
      match Auth.check_permission ~role ~narrowing ~permission with
      | Permission_allowed -> `String "allowed"
      | Permission_outside_role -> `String "outside_role"
      | Permission_outside_set _ -> `String "outside_permission_set"
  in
  `Assoc [ "read_memory", decision read_memory; "ask_observer", decision ask_observer ]
;;
