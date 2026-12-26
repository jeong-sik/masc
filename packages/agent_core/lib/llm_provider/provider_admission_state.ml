type key =
  | Endpoint of
      { kind : string
      ; base_url : string
      ; credential : string option
      }
  | Account of
      { id : Provider_config.Admission_account.t
      ; kind : string
      ; base_url : string
      }

let key ~kind ~base_url ~secret =
  Endpoint { kind; base_url; credential = Option.map Secret.shared_name secret }
;;

let account_key id ~kind ~base_url = Account { id; kind; base_url }

let key_equal left right =
  match left, right with
  | Account a, Account b -> Provider_config.Admission_account.equal a.id b.id
  | Endpoint a, Endpoint b ->
    String.equal a.kind b.kind
    && String.equal a.base_url b.base_url
    && Option.equal String.equal a.credential b.credential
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
