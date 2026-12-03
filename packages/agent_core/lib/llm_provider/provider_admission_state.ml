type endpoint =
  { kind : string
  ; base_url : string
  ; secret : Secret.identity option
  }

type key =
  | Endpoint of endpoint
  | Account of { id : Provider_config.Admission_account.t; kind : string; base_url : string }

let key ~kind ~base_url ~secret = Endpoint { kind; base_url; secret }
let account_key id ~kind ~base_url = Account { id; kind; base_url }

let key_equal left right =
  match left, right with
  | Account a, Account b -> Provider_config.Admission_account.equal a.id b.id
  | Endpoint a, Endpoint b ->
    String.equal a.kind b.kind
    && String.equal a.base_url b.base_url
    && Option.equal Secret.equal_identity a.secret b.secret
  | Account _, Endpoint _ | Endpoint _, Account _ -> false
;;

type allowance =
  { max : int
  ; priority_run_limit : int option
  }

let allowance_equal left right =
  Int.equal left.max right.max
  && Option.equal Int.equal left.priority_run_limit right.priority_run_limit
;;

type conflict =
  { kind : string
  ; base_url : string
  ; authoritative : allowance
  ; declared : allowance
  }

type 'scheduler resolution =
  { scheduler : 'scheduler
  ; conflict : conflict option
  }

type 'scheduler entry =
  { key : key
  ; scheduler : 'scheduler
  ; declared : allowance
  ; published : bool
      (** The consumer published [declared] for this identity, so it is the
          allowance every request on the identity runs under. *)
  }

type 'scheduler t = 'scheduler entry list

let empty = []

let resolve_existing key ~declared state =
  List.find_map (fun entry ->
    if not (key_equal key entry.key) then None
    else
      let conflict =
        if entry.published || allowance_equal entry.declared declared then None
        else
          let kind, base_url = match entry.key with
            | Endpoint endpoint -> endpoint.kind, endpoint.base_url
            | Account account -> account.kind, account.base_url
          in
          Some { kind; base_url; authoritative = entry.declared; declared }
      in
      Some (state, { scheduler = entry.scheduler; conflict })) state
;;

let install key ~declared ~candidate state =
  match resolve_existing key ~declared state with
  | Some resolution -> resolution
  | None ->
    let entry =
      { key
      ; scheduler = candidate
      ; declared
      ; published = false
      }
    in
    entry :: state, { scheduler = candidate; conflict = None }
;;

type 'scheduler publication =
  | Published_new of 'scheduler
  | Published_unchanged of 'scheduler
  | Published_changed of 'scheduler

let publish key ~declared ~candidate state =
  let rec loop before = function
    | [] ->
      ( { key; scheduler = candidate; declared; published = true } :: state
      , Published_new candidate )
    | entry :: after when key_equal key entry.key ->
      let unchanged = allowance_equal entry.declared declared in
      let entry = { entry with declared; published = true } in
      ( List.rev_append before (entry :: after)
      , if unchanged
        then Published_unchanged entry.scheduler
        else Published_changed entry.scheduler )
    | entry :: after -> loop (entry :: before) after
  in
  loop [] state
;;

let find_scheduler key state =
  List.find_map
    (fun entry -> if key_equal key entry.key then Some entry.scheduler else None)
    state
;;

let[@warning "-32"] test_key =
  key ~kind:"test" ~base_url:"https://provider.test" ~secret:None
;;

let%test "first declaration installs its scheduler" =
  let state, resolution =
    install test_key ~declared:{ max = 1; priority_run_limit = None } ~candidate:"first" empty
  in
  String.equal resolution.scheduler "first"
  && Option.is_none resolution.conflict
  && Option.equal String.equal (find_scheduler test_key state) (Some "first")
;;

let%test "a conflicting declaration remains conflicting and keeps the first scheduler" =
  let state, _ = install test_key ~declared:{ max = 1; priority_run_limit = None } ~candidate:"first" empty in
  match resolve_existing test_key ~declared:{ max = 5; priority_run_limit = None } state with
  | None -> false
  | Some (state, resolution) ->
    String.equal resolution.scheduler "first"
    && (match resolution.conflict with
        | Some conflict ->
          conflict.authoritative.max = 1 && conflict.declared.max = 5
        | None -> false)
    && (match resolve_existing test_key ~declared:{ max = 5; priority_run_limit = None } state with
        | Some (_, resolution) ->
          (match resolution.conflict with
           | Some conflict ->
             conflict.authoritative.max = 1 && conflict.declared.max = 5
           | None -> false)
        | None -> false)
;;

let%test "a different priority run limit is a conflict" =
  let state, _ =
    install test_key ~declared:{ max = 4; priority_run_limit = Some 3 } ~candidate:"first" empty
  in
  match resolve_existing test_key ~declared:{ max = 4; priority_run_limit = None } state with
  | Some (_, { conflict = Some conflict; _ }) ->
    conflict.authoritative.priority_run_limit = Some 3
    && Option.is_none conflict.declared.priority_run_limit
  | Some (_, { conflict = None; _ }) | None -> false
;;

let%test "a published identity resolves every declaration to the published allowance" =
  let state, _ =
    install test_key ~declared:{ max = 2; priority_run_limit = None } ~candidate:"first" empty
  in
  let state, publication =
    publish test_key ~declared:{ max = 4; priority_run_limit = Some 3 } ~candidate:"unused" state
  in
  (match publication with
   | Published_changed scheduler -> String.equal scheduler "first"
   | Published_new _ | Published_unchanged _ -> false)
  && (match resolve_existing test_key ~declared:{ max = 2; priority_run_limit = None } state with
      | Some (_, { scheduler; conflict = None }) -> String.equal scheduler "first"
      | Some (_, { conflict = Some _; _ }) | None -> false)
;;

let%test "publishing an absent identity installs its candidate" =
  match
    publish test_key ~declared:{ max = 1; priority_run_limit = None } ~candidate:"new" empty
  with
  | state, Published_new scheduler ->
    String.equal scheduler "new"
    && Option.equal String.equal (find_scheduler test_key state) (Some "new")
  | _, (Published_changed _ | Published_unchanged _) -> false
;;

let%test "a raced installer reuses the winner" =
  let state, _ = install test_key ~declared:{ max = 2; priority_run_limit = None } ~candidate:"winner" empty in
  let _, resolution =
    install test_key ~declared:{ max = 2; priority_run_limit = None } ~candidate:"loser" state
  in
  String.equal resolution.scheduler "winner"
;;
