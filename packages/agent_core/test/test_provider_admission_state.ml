open Agent_core_test_deps
open Llm_provider
open Provider_admission_state

let test_key =
  key ~kind:"test" ~base_url:"https://provider.test" ~secret:None
;;

let rules =
  [ holds "first declaration installs its scheduler" (fun () ->
      let state, resolution =
        install test_key ~declared:{ max = 1; priority_run_limit = None } ~candidate:"first" empty
      in
      String.equal resolution.scheduler "first"
      && Option.is_none resolution.conflict
      && Option.equal String.equal (find_scheduler test_key state) (Some "first"))
  ; holds "a conflicting declaration remains conflicting and keeps the first scheduler" (fun () ->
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
            | None -> false))
  ; holds "a different priority run limit is a conflict" (fun () ->
      let state, _ =
        install test_key ~declared:{ max = 4; priority_run_limit = Some 3 } ~candidate:"first" empty
      in
      match resolve_existing test_key ~declared:{ max = 4; priority_run_limit = None } state with
      | Some (_, { conflict = Some conflict; _ }) ->
        conflict.authoritative.priority_run_limit = Some 3
        && Option.is_none conflict.declared.priority_run_limit
      | Some (_, { conflict = None; _ }) | None -> false)
  ; holds "a published identity resolves every declaration to the published allowance" (fun () ->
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
          | Some (_, { conflict = Some _; _ }) | None -> false))
  ; holds "publishing an absent identity installs its candidate" (fun () ->
      match
        publish test_key ~declared:{ max = 1; priority_run_limit = None } ~candidate:"new" empty
      with
      | state, Published_new scheduler ->
        String.equal scheduler "new"
        && Option.equal String.equal (find_scheduler test_key state) (Some "new")
      | _, (Published_changed _ | Published_unchanged _) -> false)
  ; holds "an identity left out of a publication limits no request that declares nothing"
      (fun () ->
        let declared = { max = 1; priority_run_limit = None } in
        let state, (_ : string publication) =
          publish test_key ~declared ~candidate:"published" empty
        in
        let withdrawn = withdraw_others ~published:[] state in
        Option.equal String.equal (limiting test_key state) (Some "published")
        && Option.is_none (limiting test_key withdrawn)
        && Option.equal String.equal (find_scheduler test_key withdrawn) (Some "published")
        && (match
              resolve_existing test_key ~declared:{ declared with max = 2 } withdrawn
            with
            | Some (_, { scheduler = "published"; conflict = None }) -> true
            | Some _ | None -> false)
        && Option.equal String.equal
             (limiting test_key (fst (publish test_key ~declared ~candidate:"unused" withdrawn)))
             (Some "published"))
  ; holds "a raced installer reuses the winner" (fun () ->
      let state, _ = install test_key ~declared:{ max = 2; priority_run_limit = None } ~candidate:"winner" empty in
      let _, resolution =
        install test_key ~declared:{ max = 2; priority_run_limit = None } ~candidate:"loser" state
      in
      String.equal resolution.scheduler "winner")
  ]
;;

let suites = [ "provider_admission_state", rules ]
