open Agent_core_test_deps
open Llm_provider
open Slot_scheduler

let rules =
  [ holds "create with valid max_slots" (fun () ->
      Eio_main.run (fun _env ->
        let t = create ~max_slots:4 ~priority_run_limit:None in
        let s = snapshot t in
        s.max_slots = 4 && s.available = 4 && s.active = 0))
  ; holds "create rejects zero" (fun () ->
      try
        let (_ : t) = create ~max_slots:0 ~priority_run_limit:None in
        false
      with
      | Invalid_argument _ -> true)
  ; holds "create rejects negative" (fun () ->
      try
        let (_ : t) = create ~max_slots:(-1) ~priority_run_limit:None in
        false
      with
      | Invalid_argument _ -> true)
  ; holds "with_permit runs immediately when slots available" (fun () ->
      Eio_main.run (fun _env ->
        let t = create ~max_slots:2 ~priority_run_limit:None in
        let result = with_permit ~admission_class:Standard t (fun () -> 42) in
        result = 42 && (snapshot t).available = 2))
  ; holds "with_permit releases on exception" (fun () ->
      Eio_main.run (fun _env ->
        let t = create ~max_slots:2 ~priority_run_limit:None in
        (try with_permit ~admission_class:Standard t (fun () -> failwith "boom") with
         | Failure _ -> ());
        (snapshot t).available = 2))
  ; holds "snapshot reflects current state" (fun () ->
      Eio_main.run (fun _env ->
        let t = create ~max_slots:4 ~priority_run_limit:None in
        let s = snapshot t in
        s.max_slots = 4 && s.active = 0 && s.available = 4 && s.queue_length = 0))
  ; holds "snapshot during active permit" (fun () ->
      Eio_main.run (fun _env ->
        let t = create ~max_slots:2 ~priority_run_limit:None in
        with_permit ~admission_class:Standard t (fun () ->
          let s = snapshot t in
          s.active = 1 && s.available = 1)))
  ]
;;

let suites = [ "slot_scheduler", rules ]
