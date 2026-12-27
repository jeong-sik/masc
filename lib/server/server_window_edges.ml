(* A look goes over every kept row and can wait for a pool worker. *)
let look_timeout_s = 60.0

let announce_leaving ~sw ~clock ~label ~kept_rows ~next_edge ~announce =
  let expected = ref None in
  Change_driven_read.start ~sw ~clock ~label ~timeout_s:look_timeout_s ~spacing_s:0.0
    ~changes:kept_rows ~next_deadline:snd ~on_failure:ignore
    ~read:(fun () ->
      let now = Eio.Time.now clock in
      now, next_edge ~now)
    ~on_result:(fun (now, next) ->
      let left =
        match !expected with
        | Some edge -> edge <= now
        | None -> false
      in
      expected := next;
      if left then announce ())
;;
