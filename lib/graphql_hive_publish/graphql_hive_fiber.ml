type ended =
  { at : float
  ; error : string
  }

let run ~now ~on_end body =
  match body () with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn -> on_end { at = now (); error = Printexc.to_string exn }
;;
